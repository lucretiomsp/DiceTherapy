import SwiftUI

struct ContentView: View {
    @ObservedObject var host: AudioHost

    var body: some View {
        VStack(spacing: 24) {
            TestToneView(model: host.toneModel)
            SequencerView(model: host.sequencer)
            TestKeyboard(firstNote: 48, keyCount: 25,
                         noteOn: { host.noteOn($0) },
                         noteOff: { host.noteOff($0) })
                .frame(height: 140)
                .padding(.horizontal)
            VStack(spacing: 4) {
                Text(host.status)
                Text(host.midiOut.isReady
                     ? "MIDI out: virtual source “\(host.midiOut.name)”"
                     : "MIDI out unavailable")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical)
    }
}

/// A simple multi-touch keyboard (white and black keys in one row) for the Phase 1 test tone.
struct TestKeyboard: View {
    let firstNote: UInt8
    let keyCount: Int
    let noteOn: (UInt8) -> Void
    let noteOff: (UInt8) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<keyCount, id: \.self) { i in
                Key(note: firstNote + UInt8(i), noteOn: noteOn, noteOff: noteOff)
            }
        }
    }

    private struct Key: View {
        let note: UInt8
        let noteOn: (UInt8) -> Void
        let noteOff: (UInt8) -> Void
        @State private var pressed = false

        private var isBlack: Bool { [1, 3, 6, 8, 10].contains(Int(note) % 12) }

        var body: some View {
            RoundedRectangle(cornerRadius: 4)
                .fill(pressed ? Color.accentColor : (isBlack ? Color.primary : Color.secondary.opacity(0.25)))
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            if !pressed { pressed = true; noteOn(note) }
                        }
                        .onEnded { _ in
                            pressed = false
                            noteOff(note)
                        }
                )
        }
    }
}
