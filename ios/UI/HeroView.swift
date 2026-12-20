import DiceSequencer
import SwiftUI

/// The current scale (hero-view.js): the die, the root with its accidental set as a superior, the
/// scale's name and SuperCollider code, the scale tones (root lit, chord tones of bar 1 outlined
/// heavy, descending-only tones dashed), the tuning and the harmony.
struct HeroView: View {
    @ObservedObject var model: SequencerModel
    var compact = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let ctx = model.session.ctx, !model.session.harmony.isEmpty {
            content(ctx, model.session.harmony)
        } else {
            Text("Rolling…").dtNote()
        }
    }

    private func content(_ ctx: ScaleContext, _ h: [Chord]) -> some View {
        let sc = ctx.scale, acc = accStr(ctx.root.acc)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                DieButton(dice: model.dice, size: compact ? 64 : 92) { model.rollDice(reduceMotion: reduceMotion) }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 2) {
                        Text(LET[ctx.root.L]).font(.system(size: compact ? 64 : 96, weight: .black).width(.compressed))
                        if !acc.isEmpty {
                            Text(acc).font(.system(size: compact ? 26 : 40, weight: .bold).width(.condensed))
                        }
                    }
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.bottom, compact ? -12 : -18)   // the font's descender space: the name sits under the letter
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Root \(LET[ctx.root.L])\(acc)")
                    Text(sc.name).dtTitle(compact ? 20 : 28).lineLimit(2).minimumScaleFactor(0.7)
                    (Text("Scale.") + Text(sc.key).foregroundColor(Theme.print)
                        + Text(" #[\(sc.deg.map(String.init).joined(separator: ", "))]\(sc.desc.map { " / desc #[\($0.map(String.init).joined(separator: ", "))]" } ?? "")"))
                        .dtNote(11)
                        .textSelection(.enabled)
                }
            }
            FlowLayout(spacing: 4) {
                ForEach(Array(ctx.degs.enumerated()), id: \.offset) { _, d in tone(d, sc, h[0].tones) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Scale tones")
            Rectangle().fill(Theme.mid).frame(height: 1)
            HStack(alignment: .top, spacing: 12) {
                fact("Tuning", "\(TUNING[sc.ppo]?.label ?? "") · \(sc.deg.count) notes\(sc.desc != nil ? " asc/desc" : "")")
                fact("Harmony", harmonyText(ctx, h))
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func tone(_ d: Degree, _ sc: Scale, _ chordTones: Set<Int>) -> some View {
        let root = d.ai == 0, chord = !root && chordTones.contains(d.ai), descOnly = !root && !chord && !d.asc
        let sub: String
        if sc.ppo == 43 {
            let c = Int(d.sp.cents)
            sub = "\(PARTCH_R[d.step])\(c != 0 ? " \(c > 0 ? "+" : "−")\(abs(c))¢" : "")"
        } else {
            sub = d.asc ? "\(d.step)" : "\(d.step) desc"
        }
        return VStack(spacing: 2) {
            Text(pcName(d.sp)).dtFont(.monoBold, 13)
            Text(sub).dtFont(.mono, 9.5, relativeTo: .caption2).foregroundStyle(root ? Theme.ground : Theme.soft)
        }
        .foregroundStyle(root ? Theme.ground : Theme.print)
        .padding(.horizontal, 6).padding(.vertical, 5)
        .frame(minWidth: 44)
        .background(root ? Theme.print : .clear)
        .overlay(
            Rectangle().strokeBorder(chord || root ? Theme.print : Theme.mid,
                                     style: StrokeStyle(lineWidth: chord ? 2 : 1, dash: descOnly ? [3, 2] : []))
        )
    }

    private func fact(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).dtFont(.key, 11, relativeTo: .caption).textCase(.uppercase).tracking(1).foregroundStyle(Theme.soft)
            Text(value).dtFont(.monoBold, 12.5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Lays its children out in rows, wrapping to the width (the web's flex-wrap).
struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(proposal.width ?? .infinity, subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(bounds.width, subviews) {
            var x = bounds.minX
            for i in row.items {
                let s = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
                x += s.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(_ maxWidth: CGFloat, _ subviews: Subviews) -> [Row] {
        var rows: [Row] = [], row = Row()
        for (i, v) in subviews.enumerated() {
            let s = v.sizeThatFits(.unspecified)
            if !row.items.isEmpty && row.width + spacing + s.width > maxWidth {
                rows.append(row)
                row = Row()
            }
            row.width += (row.items.isEmpty ? 0 : spacing) + s.width
            row.height = max(row.height, s.height)
            row.items.append(i)
        }
        if !row.items.isEmpty { rows.append(row) }
        return rows
    }
}
