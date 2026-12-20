import CoreAudioKit
import SwiftUI

/// Principal class of the extension: the host asks it for the audio unit and for its view.
public class AudioUnitViewController: AUViewController, AUAudioUnitFactory {
    private var audioUnit: AUAudioUnit?
    private let model = TestToneModel()
    private let sequencer = SequencerModel()

    public func createAudioUnit(with componentDescription: AudioComponentDescription) throws -> AUAudioUnit {
        let au = try DTAudioUnit(componentDescription: componentDescription, options: [])
        audioUnit = au
        DispatchQueue.main.async { [weak self] in
            self?.model.connect(to: au)
            self?.sequencer.connect(to: au)
        }
        return au
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        let root = ScrollView {
            VStack(spacing: 8) {
                TestToneView(model: model)
                SequencerView(model: sequencer)
            }
        }
        let host = UIHostingController(rootView: root)
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
        preferredContentSize = CGSize(width: 400, height: 360)
    }
}
