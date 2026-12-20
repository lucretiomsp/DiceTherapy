import AVFoundation
import UIKit

/// Hosts the DiceTherapy AU in-process with AVAudioEngine, so the app plays on its own.
///
/// The audio session's events:
/// - interruption (a call, Siri, an alarm): the transport stops when it begins; when it ends the engine starts
///   again, and the transport too if it was playing and the system says to resume;
/// - route change: the MIDI latency follows the new output; unplugging headphones stops the transport (as music
///   apps do), so it does not carry on out of the speaker;
/// - media services reset: everything audio is built again from the saved state;
/// - background: playing carries on (background audio); stopped, the engine stops too, so an idle app does not
///   keep the audio hardware (and the battery) busy, and starts again on the way back.
@MainActor
final class AudioHost: ObservableObject {
    /// What went wrong with audio, nil while all is well (the UI shows it on top).
    @Published private(set) var problem: String?
    let sequencer = SequencerModel()
    /// Standalone MIDI out: other apps see the AU's MIDI output as the virtual source "DiceTherapy", or the
    /// app sends it to a destination of the user's choice.
    let midiOut: VirtualMIDIOut
    /// Where notes and clock go (the Output panel's port menus).
    let routing: MIDIRouting

    private var engine = AVAudioEngine()
    private var unit: AVAudioUnit?
    private var started = false
    private var observers: [NSObjectProtocol] = []
    private var engineObserver: NSObjectProtocol?
    private var saveWork: DispatchWorkItem?
    /// Stopped on purpose while in the background with nothing playing.
    private var idle = false
    /// The transport was playing when an interruption began.
    private var resumeAfterInterruption = false

    /// The app's own "host project": the AU's fullState (pattern, bank, checkpoint, mix), so the app
    /// reopens where it was.
    private static let stateURL: URL? = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
        .appendingPathComponent("DiceTherapy", isDirectory: true)
        .appendingPathComponent("state.plist")

    init() {
        midiOut = VirtualMIDIOut()
        routing = MIDIRouting(out: midiOut)
    }

    func start() {
        guard !started else { return }
        started = true
        do {
            try configureSession()
        } catch {
            problem = "Audio session error: \(error.localizedDescription)"
            return
        }
        // Register our own class so the AU is created inside this process (not via the extension), under a
        // subtype of its own: with the extension's description, iOS may instantiate the extension instead.
        AUAudioUnit.registerSubclass(DiceTherapyAudioUnit.self,
                                     as: AudioUnitInfo.inProcessComponentDescription,
                                     name: AudioUnitInfo.name + " (app)",
                                     version: AudioUnitInfo.version)
        observeSession()
        instantiate()
    }

    // MARK: - Private

    private var audioUnit: DTAudioUnit? { unit?.auAudioUnit as? DTAudioUnit }

    private func instantiate() {
        AVAudioUnit.instantiate(with: AudioUnitInfo.inProcessComponentDescription, options: []) { [weak self] unit, error in
            DispatchQueue.main.async { self?.didInstantiate(unit, error) }
        }
    }

    private func didInstantiate(_ unit: AVAudioUnit?, _ error: Error?) {
        guard let unit else {
            problem = "Could not load the audio unit: \(error?.localizedDescription ?? "unknown error")"
            return
        }
        self.unit = unit
        // We are the host here: take the AU's MIDI output in host time, for the virtual source (before
        // render resources are allocated). No musical context or transport blocks: the AU runs its
        // internal clock at the session's tempo.
        guard let au = unit.auAudioUnit as? DTAudioUnit else {
            // without our own class there is no sequencer to drive: say so instead of waiting forever
            problem = "The audio unit loaded as \(type(of: unit.auAudioUnit)), not the app's own: the sequencer cannot start."
            return
        }
        au.hostTimeMIDIOutputBlock = Self.makeMIDIOutputBlock(midiOut)
        au.hostTimeMIDIOutputLatency = AVAudioSession.sharedInstance().outputLatency
        routing.setClockOut = { [weak au] on in au?.midiClockOut = on }
        if let state = Self.loadState() { au.fullState = state }   // before connect: it starts from it
        sequencer.onDocumentChange = { [weak self] in self?.scheduleSave() }
        sequencer.connect(to: au)
        engine.attach(unit)
        engine.connect(unit, to: engine.mainMixerNode, format: nil)
        observeEngine()
        startEngine()
    }

    /// Runs on the audio thread: forwards notes (cable 0) and clock (cable 1) to their routes. Nonisolated so it
    /// captures no actor state.
    private nonisolated static func makeMIDIOutputBlock(_ out: VirtualMIDIOut) -> DTHostTimeMIDIOutputBlock {
        return { hostTime, cable, length, bytes in
            out.send(bytes, length: length, at: hostTime, cable: cable)
        }
    }

    // MARK: - State file

    private static func loadState() -> [String: Any]? {
        guard let url = stateURL, let data = try? Data(contentsOf: url) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    /// A second after the last change (a burst of edits writes once).
    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveState() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    private func saveState() {
        saveWork?.cancel()
        saveWork = nil
        guard let url = Self.stateURL, let au = unit?.auAudioUnit, let state = au.fullState else { return }
        sequencer.flushDocument()
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            problem = "Could not save the state: \(error.localizedDescription)"
        }
    }

    // MARK: - Engine and session

    private func startEngine() {
        guard unit != nil, !idle, !engine.isRunning else { return }
        do {
            try engine.start()
            problem = nil
        } catch {
            problem = "Engine error: \(error.localizedDescription)"
        }
    }

    private func configureSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try session.setActive(true)
    }

    private func setPlaying(_ on: Bool) {
        guard let au = audioUnit, au.internalTransportPlaying != on else { return }
        au.internalTransportPlaying = on   // the model's 30 Hz poll shows it
    }

    /// In the background with nothing playing: stop the engine and let the session go.
    private func goIdleIfStopped() {
        guard UIApplication.shared.applicationState == .background, !idle else { return }
        guard let au = audioUnit, !au.internalTransportPlaying else { return }
        idle = true
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func wakeUp() {
        guard idle else { return }
        idle = false
        try? AVAudioSession.sharedInstance().setActive(true)
        startEngine()
    }

    /// After a media services reset every audio object is dead: build them all again from the saved state.
    private func rebuild() {
        saveState()
        if let engineObserver { NotificationCenter.default.removeObserver(engineObserver) }
        engineObserver = nil
        engine.stop()
        if let unit { engine.detach(unit) }
        unit = nil
        engine = AVAudioEngine()
        idle = false
        resumeAfterInterruption = false
        do {
            try configureSession()
        } catch {
            problem = "Audio session error: \(error.localizedDescription)"
            return
        }
        instantiate()
    }

    /// `info`: the notification's number values (type, options).
    private func interruption(_ info: [String: UInt]) {
        guard let raw = info[AVAudioSessionInterruptionTypeKey],
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            // the system has stopped the engine: stop the transport too, so it does not jump on resume
            resumeAfterInterruption = audioUnit?.internalTransportPlaying ?? false
            setPlaying(false)
        case .ended:
            let options = AVAudioSession.InterruptionOptions(rawValue: info[AVAudioSessionInterruptionOptionKey] ?? 0)
            try? AVAudioSession.sharedInstance().setActive(true)
            startEngine()
            if options.contains(.shouldResume) && resumeAfterInterruption { setPlaying(true) }
            resumeAfterInterruption = false
            goIdleIfStopped()
        @unknown default:
            break
        }
    }

    private func routeChange(_ info: [String: UInt]) {
        audioUnit?.hostTimeMIDIOutputLatency = AVAudioSession.sharedInstance().outputLatency
        guard let raw = info[AVAudioSessionRouteChangeReasonKey],
              AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
        setPlaying(false)
        goIdleIfStopped()
    }

    private func observeSession() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        // The handlers get the notification's number values only (a Notification is not Sendable).
        func on(_ name: Notification.Name, _ object: Any? = nil, _ action: @escaping @MainActor (AudioHost, [String: UInt]) -> Void) {
            observers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] note in
                let host = self
                var info: [String: UInt] = [:]
                for case let (key as String, value as UInt) in note.userInfo ?? [:] { info[key] = value }
                let values = info
                Task { @MainActor in if let host { action(host, values) } }
            })
        }
        on(AVAudioSession.interruptionNotification, session) { $0.interruption($1) }
        on(AVAudioSession.routeChangeNotification, session) { $0.routeChange($1) }
        on(AVAudioSession.mediaServicesWereResetNotification, session) { host, _ in host.rebuild() }
        on(UIApplication.didEnterBackgroundNotification) { host, _ in
            host.saveState()
            host.goIdleIfStopped()
        }
        on(UIApplication.willEnterForegroundNotification) { host, _ in host.wakeUp() }
    }

    /// The engine stops itself when the hardware changes (sample rate, channels): start it again.
    private func observeEngine() {
        if let engineObserver { NotificationCenter.default.removeObserver(engineObserver) }
        engineObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                                object: engine, queue: .main) { [weak self] _ in
            let host = self
            Task { @MainActor in host?.startEngine() }
        }
    }
}
