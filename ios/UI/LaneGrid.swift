import SwiftUI
import UIKit

/// Where each step of a lane sits: beats of 4 cells, as many beats per row as fit (1, 2, 4 or 8),
/// a wider gap between bars. The same layout draws the cells, the playhead and finds the step under a
/// finger.
struct GridLayout: Equatable {
    let len: Int
    let beatsPerRow: Int
    let cell: CGSize
    let rows: Int

    static let cellGap: CGFloat = 2
    static let beatGap: CGFloat = 6
    static let barGap: CGFloat = 12
    static let rowGap: CGFloat = 6

    init(width: CGFloat, len: Int, drum: Bool) {
        let minCell: CGFloat = drum ? 16 : 26, maxCell: CGFloat = drum ? 44 : 52
        var bp = 1
        for candidate in [8, 4, 2, 1] where Self.cellWidth(width, candidate) >= minCell {
            bp = candidate
            break
        }
        // no more beats per row than the lane has
        while bp > 1 && (bp / 2) * 4 >= len { bp /= 2 }
        let w = min(maxCell, max(8, Self.cellWidth(width, bp)))
        self.len = len
        beatsPerRow = bp
        cell = CGSize(width: w, height: drum ? min(28, max(18, w * 0.8)) : w)
        rows = (len + bp * 4 - 1) / (bp * 4)
    }

    private static func gaps(_ bp: Int) -> CGFloat {
        var g = CGFloat(bp * 3) * cellGap
        for b in 1..<max(bp, 1) { g += (b % 4 == 0) ? barGap : beatGap }
        return g
    }

    private static func cellWidth(_ width: CGFloat, _ bp: Int) -> CGFloat {
        (width - gaps(bp)) / CGFloat(bp * 4)
    }

    var cellsPerRow: Int { beatsPerRow * 4 }

    func rowY(_ row: Int) -> CGFloat {
        var y: CGFloat = 0
        for r in 0..<row {
            // a row that starts a new bar gets the bar gap
            y += cell.height + ((r + 1) * cellsPerRow % 16 == 0 ? Self.barGap : Self.rowGap)
        }
        return y
    }

    var height: CGFloat { rows > 0 ? rowY(rows - 1) + cell.height : 0 }

    func colX(_ col: Int) -> CGFloat {
        let beat = col / 4
        var x = CGFloat(col) * cell.width + CGFloat(col - beat) * Self.cellGap
        if beat > 0 {
            for b in 1...beat { x += (b % 4 == 0) ? Self.barGap : Self.beatGap }
        }
        return x
    }

    func rect(_ i: Int) -> CGRect {
        CGRect(origin: CGPoint(x: colX(i % cellsPerRow), y: rowY(i / cellsPerRow)), size: cell)
    }

    /// The step under a point, or nil (between rows; a point in a gap goes to the nearest cell of its row).
    func step(at p: CGPoint) -> Int? {
        guard p.y >= -4 else { return nil }
        var row = 0
        while row < rows - 1 && p.y > rowY(row) + cell.height + Self.rowGap / 2 { row += 1 }
        guard p.y <= rowY(row) + cell.height + Self.barGap else { return nil }
        var best = 0, dist = CGFloat.infinity
        for col in 0..<cellsPerRow {
            let i = row * cellsPerRow + col
            if i >= len { break }
            let r = rect(i), d = p.x < r.minX ? r.minX - p.x : p.x > r.maxX ? p.x - r.maxX : 0
            if d < dist { dist = d; best = i }
        }
        return best
    }
}

/// A lane's steps, drawn in one Canvas (lanes-view.js fillGrid / updateLane and the `.cell` styles).
/// Notes are filled in the lane colour with their name; held steps carry a bar; steps past the
/// pattern end are outlines; a lane that is not heard prints in lavender.
///
/// Touch (lane-input.js): a tap switches a step; press and hold on a note or a step it holds, then drag,
/// to set the note's length. A quick swipe scrolls.
struct LaneGrid: View {
    let info: LaneInfo
    let layout: GridLayout
    let toggle: (Int) -> Void
    let owner: (Int) -> Int
    let drag: (_ note: Int, _ to: Int) -> Void
    let nudge: (_ note: Int, _ by: Int) -> Void

    @State private var dragNote: Int?

    var body: some View {
        let color = info.audible ? Theme.laneColor(info.id) : Theme.mid
        Canvas { ctx, _ in draw(ctx, color: color) }
            .frame(width: layout.colX(layout.cellsPerRow - 1) + layout.cell.width, height: layout.height, alignment: .topLeading)
            .contentShape(Rectangle())
            // a hold that turns into a drag wins; a quick touch-up is a tap; a quick move scrolls
            .gesture(holdAndDrag.exclusively(before: tap))
            .accessibilityElement(children: .contain)
            .accessibilityChildren { accessibilityCells }
    }

    /* ------------------------------ drawing ----------------------------- */

    private func draw(_ ctx: GraphicsContext, color: Color) {
        let w = layout.cell.width
        let nameSize = min(12, max(7, w * 0.3)), smallSize = min(9, max(6, w * 0.22))
        for (i, c) in info.cells.enumerated() {
            let r = layout.rect(i)
            switch c.kind {
            case .note:
                if c.out {
                    ctx.stroke(Path(r.insetBy(dx: 0.5, dy: 0.5)), with: .color(color), lineWidth: 1)
                } else {
                    ctx.fill(Path(r), with: .color(color))
                }
                if !info.isDrum && w >= 18 {
                    let ink = c.out ? color : Theme.ground
                    let name = Text(c.name).font(.system(size: nameSize, weight: .bold, design: .monospaced)).foregroundColor(ink)
                    if c.cents != 0 {
                        ctx.draw(name, at: CGPoint(x: r.midX, y: r.midY - smallSize * 0.55))
                        let ct = Text("\(c.cents > 0 ? "+" : "−")\(abs(c.cents))¢")
                            .font(.system(size: smallSize, weight: .medium, design: .monospaced)).foregroundColor(ink)
                        ctx.draw(ct, at: CGPoint(x: r.midX, y: r.midY + nameSize * 0.55))
                    } else {
                        ctx.draw(name, at: CGPoint(x: r.midX, y: r.midY))
                    }
                }
            case .hold, .holdEnd:
                if c.out {
                    ctx.stroke(Path(r.insetBy(dx: 0.5, dy: 0.5)), with: .color(Theme.mid), lineWidth: 1)
                } else {
                    ctx.fill(Path(r), with: .color(Theme.deep))
                }
                // the note's length as a bar through the cells it covers (into the gap before)
                let left = r.minX - GridLayout.beatGap, right = c.kind == .holdEnd ? r.minX + r.width * 0.66 : r.maxX
                let bar = CGRect(x: left, y: r.midY - 3, width: right - left, height: 6)
                if c.out {
                    var x = bar.minX
                    while x < bar.maxX {
                        ctx.fill(Path(CGRect(x: x, y: bar.minY, width: min(3, bar.maxX - x), height: bar.height)), with: .color(color))
                        x += 6
                    }
                } else {
                    ctx.fill(Path(bar), with: .color(color))
                }
            case .off:
                if c.out {
                    ctx.stroke(Path(r.insetBy(dx: 0.5, dy: 0.5)), with: .color(Theme.mid), lineWidth: 1)
                } else {
                    ctx.fill(Path(r), with: .color(Theme.deep))
                }
                if i % 4 == 0 && w >= 14 {
                    let n = Text("\(i + 1)").font(.system(size: smallSize, design: .monospaced)).foregroundColor(Theme.soft)
                    ctx.draw(n, at: CGPoint(x: r.minX + 3, y: r.minY + 2), anchor: .topLeading)
                }
            }
        }
    }

    /* ------------------------------ gestures ---------------------------- */

    private var tap: some Gesture {
        SpatialTapGesture().onEnded { v in
            if let i = layout.step(at: v.location) { toggle(i) }
        }
    }

    /// Hold on a note (or a step it holds), then drag: the note's length follows the finger.
    private var holdAndDrag: some Gesture {
        LongPressGesture(minimumDuration: 0.25)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .local))
            .onChanged { value in
                guard case .second(true, let d?) = value else { return }
                if dragNote == nil {
                    guard let i = layout.step(at: d.startLocation) else { return }
                    let own = owner(i)
                    guard own >= 0 else { return }
                    dragNote = own
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
                if let own = dragNote, let j = layout.step(at: d.location) { drag(own, j) }
            }
            .onEnded { _ in dragNote = nil }
    }

    /* ---------------------------- accessibility -------------------------- */

    /// One button per step, with the web's labels; notes get Longer / Shorter.
    private var accessibilityCells: some View {
        ZStack(alignment: .topLeading) {
            ForEach(0..<info.cells.count, id: \.self) { i in
                let r = layout.rect(i), own = info.cells[i].owner
                Color.clear
                    .frame(width: r.width, height: r.height)
                    .offset(x: r.minX, y: r.minY)
                    .accessibilityElement()
                    .accessibilityLabel(info.label(i))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { toggle(i) }
                    .accessibilityAction(named: "Longer") { if own >= 0 { nudge(own, 1) } }
                    .accessibilityAction(named: "Shorter") { if own >= 0 { nudge(own, -1) } }
            }
        }
    }
}

/// The playing step of a lane: an outline in white (`.cell.now`). Observes the clock alone, so the
/// lane's Canvas is not drawn again on every step.
struct PlayheadOverlay: View {
    @ObservedObject var clock: PlayheadClock
    let layout: GridLayout
    let steps: Int

    var body: some View {
        let g = clock.step
        Canvas { ctx, _ in
            guard g >= 0, g < steps, layout.len > 0 else { return }
            let r = layout.rect(g % layout.len).insetBy(dx: -2, dy: -2)
            ctx.stroke(Path(r), with: .color(Theme.print), lineWidth: 2)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
