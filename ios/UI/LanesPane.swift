import DiceSequencer
import SwiftUI

/// The sequencer: the melody lanes in their pane, the drum lanes in theirs (index.html `.seq`), each
/// with M ALL / S ALL. `width` is the width the panes get (the lane grids wrap to it).
struct LanesPane: View {
    @ObservedObject var model: SequencerModel
    let width: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            pane(.synth, title: "Melodies", note: "8 synths on the scale and its chords", background: Theme.ground)
            pane(.drum, title: "Drums", note: "every hit is C3 · the dice change only the rhythm", background: Theme.drumPane)
        }
    }

    private func pane(_ group: LaneGroup, title: String, note: String, background: Color) -> some View {
        let padding: CGFloat = 12
        let lanes = model.lanes.filter { $0.isDrum == (group == .drum) }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).dtTitle(24).accessibilityAddTraits(.isHeader)
                    Text(note).dtNote(11)
                }
                Spacer(minLength: 0)
                groupKeys(group, name: title.lowercased())
            }
            .padding(.top, 14)
            ForEach(lanes) { info in
                if info.id != lanes.first?.id { Rectangle().fill(Theme.mid).frame(height: 1) }
                LaneRow(info: info, mix: model.mix[info.id], width: width - 2 * padding, model: model)
                    .equatable()
            }
        }
        .padding(.horizontal, padding)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background)
    }

    private func groupKeys(_ group: LaneGroup, name: String) -> some View {
        let m = model.groupState(group, .muted), s = model.groupState(group, .solo)
        return HStack(spacing: 6) {
            Button("M ALL") { model.toggleGroup(group, .muted) }
                .buttonStyle(KeyStyle(on: m == .all, mixed: m == .mixed))
                .accessibilityLabel("Mute all \(name) lanes")
            Button("S ALL") { model.toggleGroup(group, .solo) }
                .buttonStyle(KeyStyle(on: s == .all, mixed: s == .mixed, tint: Theme.solo))
                .accessibilityLabel("Solo all \(name) lanes")
        }
    }
}
