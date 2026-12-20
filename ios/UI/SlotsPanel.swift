import DiceSequencer
import SwiftUI

/// The 16 pattern slots (slots-view.js): lit = heard, solid = holds a pattern, outline = empty; the slot
/// picked while playing blinks until the next bar line. Store keeps the playing slot now.
struct SlotsPanel: View {
    @ObservedObject var model: SequencerModel
    /// slots per row (4 as on the web; 8 in a short window)
    var columns = 4
    var showHeader = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showHeader {
                HStack(spacing: 12) {
                    Text("Patterns").dtTitle(20).fixedSize().accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    info.minimumScaleFactor(0.7)
                    Button("Store") { model.storeSlot() }
                        .buttonStyle(TextKeyStyle())
                        .accessibilityLabel("Store the playing pattern in its slot")
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: columns), spacing: 4) {
                ForEach(0..<PatternBank.slotCount, id: \.self) { i in slot(i) }
            }
        }
    }

    var info: some View {
        Text(model.waitingSlot.map { "→ \($0 + 1) at the next bar" } ?? "Pattern \((model.heardSlot ?? model.activeSlot) + 1)")
            .dtFont(.monoBold, 12).foregroundStyle(Theme.soft)
            .lineLimit(1)
            .accessibilityAddTraits(.updatesFrequently)
    }

    private func slot(_ i: Int) -> some View {
        let heard = i == (model.heardSlot ?? model.activeSlot), waiting = i == model.waitingSlot
        let filled = model.storedSlots.contains(i)
        return Button { model.selectSlot(i) } label: {
            Text("\(i + 1)")
                .dtFont(.title, 19).monospacedDigit()
                .frame(maxWidth: .infinity, minHeight: columns > 4 ? 36 : 46)
                .foregroundStyle(heard ? Theme.ground : filled ? Theme.print : Theme.soft)
                .background(heard ? Theme.print : filled ? Theme.deep : .clear)
                .overlay(Rectangle().strokeBorder(Theme.mid, lineWidth: heard || filled ? 0 : 1))
                .overlay { if waiting { WaitingOutline() } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Pattern \(i + 1)\(heard ? ", playing" : filled ? "" : ", empty")\(waiting ? ", next" : "")")
        .accessibilityAddTraits(heard ? .isSelected : [])
    }
}

/// A thick outline that blinks twice a second (steady with Reduce Motion).
private struct WaitingOutline: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            Rectangle().strokeBorder(Theme.print, lineWidth: 3)
        } else {
            TimelineView(.periodic(from: .now, by: 0.25)) { t in
                let on = Int(t.date.timeIntervalSinceReferenceDate * 4) % 2 == 0
                Rectangle().strokeBorder(Theme.print, lineWidth: on ? 3 : 0)
            }
        }
    }
}
