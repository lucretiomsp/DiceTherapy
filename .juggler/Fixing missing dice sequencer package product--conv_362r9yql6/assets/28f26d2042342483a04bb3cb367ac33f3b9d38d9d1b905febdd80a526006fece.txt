import DiceSequencer
import SwiftUI

/// Phase 3 sequencer controls, shared by the app and the extension: owns the Session, rolls it, and hands
/// each new pattern to the audio unit. Main thread only (the Session is not thread-safe).
final class SequencerModel: ObservableObject {
    @Published private(set) var scaleName = "–"
    @Published private(set) var steps = 16
    @Published private(set) var playhead = -1
    @Published private(set) var isPlaying = false
    @Published private(set) var followsHost = false
    @Published var bpm: Double = 136 {
        didSet {
            guard bpm != oldValue else { return }
            session.bpm = bpm
            pushPattern()
        }
    }

    let session = Session()
    private var unit: DTAudioUnit?
    private var timer: Timer?

    func connect(to unit: DTAudioUnit) {
        self.unit = unit
        if session.tracks.isEmpty { session.bpm = bpm; session.roll() }
        pushPattern()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.poll() }
    }

    deinit { timer?.invalidate() }

    func roll() {
        session.roll()
        pushPattern()
    }

    /// Internal transport (the standalone app, or a host without a transport).
    func togglePlay() {
        guard let unit else { return }
        unit.internalTransportPlaying.toggle()
        poll()
    }

    private func pushPattern() {
        guard let unit, !session.tracks.isEmpty else { return }
        var pattern = session.makePattern()
        withUnsafeBytes(of: &pattern) { unit.setPattern($0.baseAddress!, size: UInt($0.count)) }
        scaleName = session.ctx?.scale.name ?? "–"
        steps = session.steps
    }

    private func poll() {
        guard let unit else { return }
        let step = unit.playheadStep
        if playhead != step { playhead = step }
        if followsHost != unit.followsHostTransport { followsHost = unit.followsHostTransport }
        let playing = followsHost ? step >= 0 : unit.internalTransportPlaying
        if isPlaying != playing { isPlaying = playing }
    }
}

struct SequencerView: View {
    @ObservedObject var model: SequencerModel

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Button { model.roll() } label: { Label("Roll", systemImage: "dice") }
                    .buttonStyle(.borderedProminent)
                if model.followsHost {
                    Text(model.isPlaying ? "Playing (host)" : "Host transport stopped")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Button { model.togglePlay() } label: {
                        Label(model.isPlaying ? "Stop" : "Play", systemImage: model.isPlaying ? "stop.fill" : "play.fill")
                    }
                    .buttonStyle(.bordered)
                }
            }
            Text("\(model.scaleName) · \(model.steps) steps")
                .font(.footnote)
                .foregroundStyle(.secondary)
            StepRuler(steps: model.steps, playhead: model.playhead)
                .frame(height: 10)
            if !model.followsHost {
                HStack {
                    Text("\(Int(model.bpm)) BPM").monospacedDigit().frame(width: 72, alignment: .leading)
                    Slider(value: $model.bpm, in: 60...200, step: 1)
                }
                .font(.footnote)
            }
        }
        .padding(.horizontal)
        .frame(maxWidth: 480)
    }
}

/// One cell per step; the playing one lit. Long patterns get thinner cells.
private struct StepRuler: View {
    let steps: Int
    let playhead: Int

    var body: some View {
        HStack(spacing: steps > 32 ? 0.5 : 1) {
            ForEach(0..<max(steps, 1), id: \.self) { i in
                Rectangle()
                    .fill(i == playhead ? Color.accentColor
                          : (i % 16 == 0 ? Color.secondary.opacity(0.6) : Color.secondary.opacity(0.25)))
            }
        }
    }
}
