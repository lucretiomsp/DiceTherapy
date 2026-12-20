import SwiftUI

/// The standalone app: the shared UI, with MIDI going out through the app's virtual source.
struct ContentView: View {
    @ObservedObject var host: AudioHost

    var body: some View {
        MainView(model: host.sequencer,
                 midiDestination: host.midiOut.isReady
                     ? "the virtual source “\(host.midiOut.name)”: pick it as the input in the other app"
                     : "unavailable (CoreMIDI could not create the virtual source)",
                 status: host.problem)
    }
}
