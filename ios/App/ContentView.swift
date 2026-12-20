import SwiftUI

/// The standalone app: the shared UI, with MIDI going out through the app's virtual source or the port chosen
/// in the Output panel.
struct ContentView: View {
    @ObservedObject var host: AudioHost

    var body: some View {
        MainView(model: host.sequencer,
                 midiDestination: host.midiOut.isReady
                     ? "to the Notes port above"
                     : "unavailable (CoreMIDI could not create the virtual source)",
                 ports: host.midiOut.isReady ? host.routing.settings : nil,
                 status: host.problem)
    }
}
