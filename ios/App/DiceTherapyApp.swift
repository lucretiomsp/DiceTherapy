import SwiftUI

@main
struct DiceTherapyApp: App {
    @StateObject private var host = AudioHost()

    var body: some Scene {
        WindowGroup {
            ContentView(host: host)
                .onAppear { host.start() }
        }
    }
}
