import SwiftUI
import UIKit

/// The die's face and its tumble, shared by every die on screen (die-view.js): a roll tumbles through
/// a few faces in hard frames, then the action runs and the die lands on a random face, with a tap of
/// haptics. A roll is ignored while one is under way.
final class DiceRoller: ObservableObject {
    @Published private(set) var face = 5
    /// tumble frame, 0 at rest
    @Published private(set) var frame = 0
    private(set) var rolling = false

    func roll(reduceMotion: Bool, onLanded: @escaping () -> Void) {
        guard !rolling else { return }
        rolling = true
        let finish = { [weak self] in
            onLanded()
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            self?.face = Int.random(in: 1...6)
            self?.frame = 0
            self?.rolling = false
        }
        if reduceMotion { finish(); return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        var n = 0
        Timer.scheduledTimer(withTimeInterval: 0.075, repeats: true) { [weak self] t in
            n += 1
            self?.face = Int.random(in: 1...6)
            self?.frame = n
            if n >= 7 { t.invalidate(); finish() }
        }
    }
}

/// Pip positions on a 100×100 face (icons.js).
private let PIPS: [String: CGPoint] = [
    "tl": CGPoint(x: 28, y: 28), "tr": CGPoint(x: 72, y: 28), "ml": CGPoint(x: 28, y: 50), "c": CGPoint(x: 50, y: 50),
    "mr": CGPoint(x: 72, y: 50), "bl": CGPoint(x: 28, y: 72), "br": CGPoint(x: 72, y: 72),
]
private let FACES: [Int: [String]] = [
    1: ["c"], 2: ["tl", "br"], 3: ["tl", "c", "br"], 4: ["tl", "tr", "bl", "br"],
    5: ["tl", "tr", "c", "bl", "br"], 6: ["tl", "tr", "ml", "mr", "bl", "br"],
]

/// A die face as one shape with the pips cut out (fill it with eoFill): the web's dice icon, used for
/// every regenerate and reroll key, and the big die.
struct DieShape: Shape {
    var face = 5
    var pipScale: CGFloat = 1

    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 100, o = CGPoint(x: rect.midX - 50 * s, y: rect.midY - 50 * s)
        var p = Path(CGRect(x: o.x + 2 * s, y: o.y + 2 * s, width: 96 * s, height: 96 * s))
        let h = 8.5 * pipScale
        for name in FACES[face] ?? [] {
            guard let c = PIPS[name] else { continue }
            p.addRect(CGRect(x: o.x + (c.x - h) * s, y: o.y + (c.y - h) * s, width: 2 * h * s, height: 2 * h * s))
        }
        return p
    }
}

/// The big die: tap to roll (new scale, root and patterns).
struct DieButton: View {
    @ObservedObject var dice: DiceRoller
    var size: CGFloat = 92
    let roll: () -> Void

    var body: some View {
        Button(action: roll) {
            DieShape(face: dice.face)
                .fill(Theme.print, style: FillStyle(eoFill: true))
                .frame(width: size, height: size)
                .rotationEffect(.degrees(Double(-45 * dice.frame)))
                .offset(y: dice.frame == 0 ? 0 : -size * 0.12 * sin(Double(dice.frame) / 8 * .pi))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Roll the dice: new scale, root and patterns")
    }
}

/// The small dice icon for keys.
struct DiceIcon: View {
    var size: CGFloat = 20

    var body: some View {
        DieShape(face: 5, pipScale: 0.9)
            .fill(style: FillStyle(eoFill: true))
            .frame(width: size, height: size)
    }
}
