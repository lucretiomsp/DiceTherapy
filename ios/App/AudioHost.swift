import AVFoundation
import UIKit

/// Hosts the DiceTherapy AU in-process with AVAudioEngine, so the app plays on its own.
@MainActor
final class AudioHost: ObservableObject {
    /// What went wrong with audio, nil while all is well (the UI shows it on top).
    @Published private(set) var problem: String?
    let sequencer = SequencerModel()
    /// Standalone MIDI out: other apps see the AU's MIDI output as the virtual source "DiceTherapy".
    let midiOut = VirtualMIDIOut()

    private let engine = AVAudioEngine()
    private var unit: AVAudioUnit?
    private var observers: [NSObjectProtocol] = []
    private var saveWork: DispatchWorkItem?

    /// The app's own "host project": the AU's fullState (pattern, bank, checkpoint, mix), so the app
    /// reopens where it was.
    private static let stateURL: URL? = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
        .appendingPathComponent("DiceTherapy", isDirectory: true)
        .appendingPathComponent("state.plist")

    func start() {
        guard unit == nil else { return }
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
        AVAudioUnit.instantiate(with: AudioUnitInfo.inProcessComponentDescription, options: []) { [weak self] unit, error in
            DispatchQueue.main.async { self?.didInstantiate(unit, error) }
        }
    }

    // MARK: - Private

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
        if let state = Self.loadState() { au.fullState = state }   // before connect: it starts from it
        sequencer.onDocumentChange = { [weak self] in self?.scheduleSave() }
        sequencer.connect(to: au)
        engine.attach(unit)
        engine.connect(unit, to: engine.mainMixerNode, format: nil)
        startEngine()
        observeSession()
    }

    /// Runs on the audio thread: forwards to the virtual source. Nonisolated so it captures no actor state.
    private nonisolated static func makeMIDIOutputBlock(_ out: VirtualMIDIOut) -> DTHostTimeMIDIOutputBlock {
        return { hostTime, _, length, bytes in
            out.send(bytes, length: length, at: hostTime)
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

    private func startEngine() {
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

    private func observeSession() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification,
                                            object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
            let host = self
            Task { @MainActor in
                try? AVAudioSession.sharedInstance().setActive(true)
                host?.startEngine()
            }
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            let host = self
            Task { @MainActor in host?.saveState() }
        })
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange,
                                            object: engine, queue: .main) { [weak self] _ in
            let host = self
            Task { @MainActor in host?.startEngine() }
        })
    }
}
