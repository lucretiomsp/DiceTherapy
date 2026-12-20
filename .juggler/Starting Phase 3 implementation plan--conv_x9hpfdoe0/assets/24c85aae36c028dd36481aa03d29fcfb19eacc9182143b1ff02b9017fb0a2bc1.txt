import AVFoundation

/// Hosts the DiceTherapy AU in-process with AVAudioEngine, so the app plays on its own.
@MainActor
final class AudioHost: ObservableObject {
    @Published private(set) var status = "Starting…"
    let toneModel = TestToneModel()
    let sequencer = SequencerModel()
    /// Standalone MIDI out: other apps see the AU's MIDI output as the virtual source "DiceTherapy".
    let midiOut = VirtualMIDIOut()

    private let engine = AVAudioEngine()
    private var unit: AVAudioUnit?
    private var scheduleMIDI: AUScheduleMIDIEventBlock?
    private var observers: [NSObjectProtocol] = []

    func start() {
        guard unit == nil else { return }
        do {
            try configureSession()
        } catch {
            status = "Audio session error: \(error.localizedDescription)"
            return
        }
        // Register our own class so the AU is created inside this process (not via the extension).
        AUAudioUnit.registerSubclass(DTAudioUnit.self,
                                     as: AudioUnitInfo.componentDescription,
                                     name: AudioUnitInfo.name,
                                     version: AudioUnitInfo.version)
        AVAudioUnit.instantiate(with: AudioUnitInfo.componentDescription, options: []) { [weak self] unit, error in
            DispatchQueue.main.async { self?.didInstantiate(unit, error) }
        }
    }

    func noteOn(_ note: UInt8, velocity: UInt8 = 100) { sendMIDI([0x90, note, velocity]) }
    func noteOff(_ note: UInt8) { sendMIDI([0x80, note, 0]) }

    // MARK: - Private

    private func didInstantiate(_ unit: AVAudioUnit?, _ error: Error?) {
        guard let unit else {
            status = "Could not load the audio unit: \(error?.localizedDescription ?? "unknown error")"
            return
        }
        self.unit = unit
        // We are the host here: take the AU's MIDI output in host time, for the virtual source (before
        // render resources are allocated). No musical context or transport blocks: the AU runs its
        // internal clock at the session's tempo.
        if let au = unit.auAudioUnit as? DTAudioUnit {
            au.hostTimeMIDIOutputBlock = Self.makeMIDIOutputBlock(midiOut)
            au.hostTimeMIDIOutputLatency = AVAudioSession.sharedInstance().outputLatency
            sequencer.connect(to: au)
        }
        engine.attach(unit)
        engine.connect(unit, to: engine.mainMixerNode, format: nil)
        toneModel.connect(to: unit.auAudioUnit)
        startEngine()
        observeSession()
    }

    /// Runs on the audio thread: forwards to the virtual source. Nonisolated so it captures no actor state.
    private nonisolated static func makeMIDIOutputBlock(_ out: VirtualMIDIOut) -> DTHostTimeMIDIOutputBlock {
        return { hostTime, _, length, bytes in
            out.send(bytes, length: length, at: hostTime)
        }
    }

    private func startEngine() {
        do {
            try engine.start()
            scheduleMIDI = unit?.auAudioUnit.scheduleMIDIEventBlock
            status = "Running"
        } catch {
            status = "Engine error: \(error.localizedDescription)"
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
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange,
                                            object: engine, queue: .main) { [weak self] _ in
            let host = self
            Task { @MainActor in host?.startEngine() }
        })
    }

    private func sendMIDI(_ bytes: [UInt8]) {
        guard let scheduleMIDI else { return }
        bytes.withUnsafeBufferPointer { buf in
            scheduleMIDI(AUEventSampleTimeImmediate, 0, buf.count, buf.baseAddress!)
        }
    }
}
