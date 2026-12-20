import AudioToolbox
import CoreAudioKit
import DiceSequencer
import Foundation

/// The audio unit the extension and the app create: DTAudioUnit (Objective-C++, the kernel, parameters,
/// fullState) plus what needs the Swift sequencer: factory presets, rolled from fixed seeds
/// (FactoryPreset), and user presets, kept by AUAudioUnit's own store as fullState dictionaries.
final class DiceTherapyAudioUnit: DTAudioUnit {
    private static let factory: [AUAudioUnitPreset] = FactoryPreset.all.enumerated().map { i, p in
        let preset = AUAudioUnitPreset()
        preset.number = i
        preset.name = p.name
        return preset
    }

    private var preset: AUAudioUnitPreset?

    override var factoryPresets: [AUAudioUnitPreset]? { Self.factory }

    override var supportsUserPresets: Bool { true }

    /// The view adapts to any size (a strip, the compact layout, the wide one), so every size the host
    /// offers is fine.
    override func supportedViewConfigurations(_ availableViewConfigurations: [AUAudioUnitViewConfiguration]) -> IndexSet {
        IndexSet(integersIn: 0..<availableViewConfigurations.count)
    }

    /// Factory preset (number >= 0): its pattern goes into the active slot, undoably; the mix stays.
    /// User preset (number < 0): its whole state, as saved.
    override var currentPreset: AUAudioUnitPreset? {
        get { preset }
        set {
            guard let newValue else { preset = nil; return }
            if newValue.number >= 0 {
                guard FactoryPreset.all.indices.contains(newValue.number) else { return }
                loadFactory(FactoryPreset.all[newValue.number])
            } else {
                guard let state = try? presetState(for: newValue) else { return }
                fullStateForDocument = state   // setFullState: parameters, then the document
            }
            preset = newValue
        }
    }

    /// A running workspace loads the pattern; before there is one, the preset becomes the document it
    /// starts from.
    private func loadFactory(_ p: FactoryPreset) {
        let snapshot = p.snapshot().json()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let handler = self.documentHandler {
                handler(.loadPattern, snapshot)
            } else {
                self.documentData = p.document().json()
            }
        }
    }
}
