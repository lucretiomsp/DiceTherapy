import CoreAudioKit
import SwiftUI

/// Principal class of the extension: the host asks it for the audio unit and for its view.
public class AudioUnitViewController: AUViewController, AUAudioUnitFactory {
    private var audioUnit: AUAudioUnit?
    private let sequencer = SequencerModel()

    public func createAudioUnit(with componentDescription: AudioComponentDescription) throws -> AUAudioUnit {
        let au = try DiceTherapyAudioUnit(componentDescription: componentDescription, options: [])
        audioUnit = au
        DispatchQueue.main.async { [weak self] in
            self?.sequencer.connect(to: au)
        }
        return au
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        let root = MainView(model: sequencer,
                            midiDestination: "the host routes “DiceTherapy Out” (in AUM: the MIDI routing matrix)")
        let host = UIHostingController(rootView: root)
        host.view.backgroundColor = .black
        view.backgroundColor = .black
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
        // landscape-first: the wide layout by default; the view adapts to whatever size the host gives it
        preferredContentSize = CGSize(width: 960, height: 540)
    }
}
