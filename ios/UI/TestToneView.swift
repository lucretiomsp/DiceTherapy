import AudioToolbox
import SwiftUI

/// Model for the Phase 1 view: mirrors the master gain parameter (host automation included).
final class TestToneModel: ObservableObject {
    @Published var gain: Float = 0.8 {
        didSet {
            guard !isSyncing, gain != oldValue else { return }
            gainParameter?.setValue(gain, originator: observerToken)
        }
    }

    private var tree: AUParameterTree?
    private var gainParameter: AUParameter?
    private var observerToken: AUParameterObserverToken?
    private var isSyncing = false

    /// Updates the slider from the AU without writing the value back.
    private func sync(_ value: AUValue) {
        isSyncing = true
        gain = value
        isSyncing = false
    }

    func connect(to audioUnit: AUAudioUnit) {
        guard let tree = audioUnit.parameterTree,
              let param = tree.parameter(withAddress: DTParameterAddress.masterGain.rawValue) else { return }
        self.tree = tree
        gainParameter = param
        sync(param.value)
        observerToken = tree.token(byAddingParameterObserver: { [weak self] address, value in
            guard address == DTParameterAddress.masterGain.rawValue else { return }
            DispatchQueue.main.async { self?.sync(value) }
        })
    }

    deinit {
        if let token = observerToken { tree?.removeParameterObserver(token) }
    }
}

struct TestToneView: View {
    @ObservedObject var model: TestToneModel

    var body: some View {
        VStack(spacing: 16) {
            Text("🎲 DiceTherapy")
                .font(.title2.bold())
            Text("Phase 3: rolled patterns play on test tones (every lane) and go out as MIDI, lane k on channel k. A keyboard plays the test tone too.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack {
                Image(systemName: "speaker.fill")
                Slider(value: $model.gain, in: 0...1)
                Image(systemName: "speaker.wave.3.fill")
            }
        }
        .padding()
        .frame(maxWidth: 480)
    }
}
