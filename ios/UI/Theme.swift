import SwiftUI

/// The web app's look (css/tokens.css): flat fills, square corners, high contrast, always dark.
/// Purple is the panel; a lane that is not heard prints in its lavender (`mid`). Each lane has its own
/// hue, and drums repeat the melody hues one step deeper on their own pane colour.
enum Theme {
    static let ground = Color(hex: 0x000000)
    /// keys, empty steps
    static let deep = Color(hex: 0x48237A)
    /// muted notes, rules, ticks
    static let mid = Color(hex: 0x9A78DC)
    /// secondary type
    static let soft = Color(hex: 0xC2AEF0)
    /// type and lit keys
    static let print = Color(hex: 0xF7F2FF)
    /// the play key while playing
    static let go = Color(hex: 0x4FE58C)
    /// a lit S (the usual solo colour, never confused with a lit M)
    static let solo = Color(hex: 0xFFD23F)
    /// the drum pane
    static let drumPane = Color(hex: 0x1F0A3A)

    /// by lane: saw, square, tri, bell, acid, pluck, pad, organ, then kick ... rides
    static let lane: [Color] = [
        0xFF9933, 0x4F9DFF, 0x4FE58C, 0xFFE14D, 0xDC6CFF, 0xFF5C5C, 0xB0B0B0, 0x3FE6E6,
        0xD9711C, 0x3A7BE0, 0x22B464, 0xD9B21A, 0xB14FE0, 0xE03E3E, 0x8E8E8E, 0x1FB0B0,
    ].map { Color(hex: $0) }

    static func laneColor(_ k: Int) -> Color { lane.indices.contains(k) ? lane[k] : print }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: 1)
    }
}

/* ------------------------------- type -------------------------------- */

/// The web's two faces: a condensed heavy sans (Archivo) for names and keys, a mono (IBM Plex Mono)
/// for data. Sizes follow Dynamic Type up to 1.4× (AU windows are small), see the root's cap too.
struct DTFont: ViewModifier {
    enum Face { case title, key, mono, monoBold }

    @ScaledMetric private var size: CGFloat
    private let base: CGFloat
    private let face: Face

    init(_ face: Face, _ base: CGFloat, relativeTo style: Font.TextStyle = .body) {
        self.face = face
        self.base = base
        _size = ScaledMetric(wrappedValue: base, relativeTo: style)
    }

    func body(content: Content) -> some View {
        let s = min(size, base * 1.4)
        switch face {
        case .title: return content.font(.system(size: s, weight: .heavy).width(.condensed))
        case .key: return content.font(.system(size: s, weight: .bold).width(.condensed))
        case .mono: return content.font(.system(size: s, weight: .regular, design: .monospaced))
        case .monoBold: return content.font(.system(size: s, weight: .semibold, design: .monospaced))
        }
    }
}

extension View {
    func dtFont(_ face: DTFont.Face, _ size: CGFloat, relativeTo style: Font.TextStyle = .body) -> some View {
        modifier(DTFont(face, size, relativeTo: style))
    }

    /// A panel heading: condensed, heavy, upper case.
    func dtTitle(_ size: CGFloat = 20) -> some View {
        dtFont(.title, size, relativeTo: .headline).textCase(.uppercase).tracking(0.6)
    }

    /// Small secondary type in the lavender.
    func dtNote(_ size: CGFloat = 11) -> some View {
        dtFont(.mono, size, relativeTo: .caption).foregroundStyle(Theme.soft)
    }
}

/* ------------------------------- keys -------------------------------- */

/// A square key (the web's `.ib`): deep purple, lit in white when on; `tint` lights it in another
/// colour (yellow for S); `mixed` draws an outline (some lanes of a pane, not all).
struct KeyStyle: ButtonStyle {
    var on = false
    var mixed = false
    var tint: Color = Theme.print
    var minWidth: CGFloat = 40
    var height: CGFloat = 40

    func makeBody(configuration: Configuration) -> some View {
        KeyBody(configuration: configuration, style: self)
    }

    private struct KeyBody: View {
        let configuration: ButtonStyleConfiguration
        let style: KeyStyle
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .dtFont(.key, 15)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(minWidth: style.minWidth, minHeight: style.height)
                .foregroundStyle(style.on ? Theme.ground : style.mixed ? style.tint : (isEnabled ? Theme.print : Theme.mid))
                .background(style.on ? style.tint : Theme.deep)
                .overlay(Rectangle().strokeBorder(style.mixed ? style.tint : .clear, lineWidth: 2))
                .opacity(configuration.isPressed ? 0.7 : 1)
                .contentShape(Rectangle())
        }
    }
}

/// A text key (the web's `.btn`): small spaced capitals.
struct TextKeyStyle: ButtonStyle {
    var prominent = false
    var height: CGFloat = 40

    func makeBody(configuration: Configuration) -> some View {
        TextKeyBody(configuration: configuration, prominent: prominent, height: height)
    }

    private struct TextKeyBody: View {
        let configuration: ButtonStyleConfiguration
        let prominent: Bool
        let height: CGFloat
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .dtFont(.key, 12, relativeTo: .footnote)
                .textCase(.uppercase)
                .tracking(1.2)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(minHeight: height)
                .foregroundStyle(prominent ? Theme.ground : isEnabled ? Theme.print : Theme.mid)
                .background(prominent ? Theme.print : Theme.deep)
                .opacity(configuration.isPressed ? 0.7 : 1)
                .contentShape(Rectangle())
        }
    }
}

/// A row of keys, one lit (the web's `.seg`, a radio group); none when the selection is nil.
struct Segmented<T: Hashable>: View {
    let options: [T]
    let selection: T?
    let title: (T) -> String
    let pick: (T) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { o in
                Button(title(o)) { pick(o) }
                    .buttonStyle(KeyStyle(on: o == selection, minWidth: 44))
                    .accessibilityAddTraits(o == selection ? .isSelected : [])
            }
        }
    }
}

/// A labelled fader with its value at the right (the web's `.slider`).
struct Fader: View {
    let label: String
    let value: String
    @Binding var amount: Double
    let range: ClosedRange<Double>
    var step: Double = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(label).dtFont(.key, 13).textCase(.uppercase).tracking(1)
                Spacer()
                Text(value).dtFont(.monoBold, 12).monospacedDigit()
            }
            Slider(value: $amount, in: range, step: step)
                .tint(Theme.print)
                .accessibilityLabel(label)
                .accessibilityValue(value)
        }
    }
}

/// A panel: content on the ground, a rule above (the web's `.panel`).
struct Panel<Content: View>: View {
    var background: Color = Theme.ground
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background)
            .overlay(alignment: .top) { Rectangle().fill(Theme.mid).frame(height: 1) }
    }
}
