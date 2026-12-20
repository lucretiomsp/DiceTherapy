import AudioToolbox
import DiceSequencer
import SwiftUI

/// One lane (lanes-view.js laneHeadHTML + the grid): number, name, MIDI channel, register; M, S and
/// reroll; Steps, Shift, Gate and the mix; where the rhythm came from; the steps.
///
/// Equatable on what it shows, so a change to another lane does not draw this one again. The model is
/// held, not observed: every action goes through it.
struct LaneRow: View, Equatable {
    let info: LaneInfo
    let mix: LaneMix
    let width: CGFloat
    let model: SequencerModel

    static func == (a: LaneRow, b: LaneRow) -> Bool { a.info == b.info && a.mix == b.mix && a.width == b.width }

    @State private var showMix = false

    private var k: Int { info.id }
    private var color: Color { Theme.laneColor(k) }

    var body: some View {
        let layout = GridLayout(width: width, len: info.len, drum: info.isDrum)
        VStack(alignment: .leading, spacing: 8) {
            head
            controls
            source
            LaneGrid(info: info, layout: layout,
                     toggle: { model.toggleStep(k, $0) },
                     owner: { model.owner(k, $0) },
                     drag: { model.drag(k, note: $0, to: $1) },
                     nudge: { model.nudgeDur(k, note: $0, by: $1) })
                .overlay(alignment: .topLeading) { PlayheadOverlay(clock: model.clock, layout: layout, steps: info.steps) }
                .accessibilityLabel("\(info.name) steps")
        }
        .padding(.vertical, 12)
    }

    private var head: some View {
        HStack(spacing: 8) {
            Text("\(k + 1)")
                .dtFont(.title, 15)
                .foregroundStyle(Theme.ground)
                .frame(width: 28, height: 28)
                .background(color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(info.name).dtTitle(20).foregroundStyle(color).lineLimit(1)
                    Text("CH \(info.channel)")
                        .dtFont(.title, 15).tracking(0.8).foregroundStyle(color)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .overlay(Rectangle().strokeBorder(color, lineWidth: 2))
                        .accessibilityLabel("MIDI channel \(info.channel)")
                }
                Text(info.range).dtNote(10).lineLimit(1)
            }
            .minimumScaleFactor(0.7)
            Spacer(minLength: 4)
            Button("M") { model.toggleMute(k) }
                .buttonStyle(KeyStyle(on: info.muted))
                .accessibilityLabel("Mute \(info.name)")
                .accessibilityAddTraits(info.muted ? .isSelected : [])
            Button("S") { model.toggleSolo(k) }
                .buttonStyle(KeyStyle(on: info.solo, tint: Theme.solo))
                .accessibilityLabel("Solo \(info.name)")
                .accessibilityAddTraits(info.solo ? .isSelected : [])
            Button { model.rerollTrack(k) } label: { DiceIcon(size: 22) }
                .buttonStyle(KeyStyle())
                .accessibilityLabel("Reroll the \(info.name) track")
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            labelled("Steps") {
                Menu {
                    Picker("Steps", selection: Binding(get: { info.len }, set: { model.setTrackLen(k, $0) })) {
                        ForEach(Array(MINL...MAXL), id: \.self) { Text("\($0)").tag($0) }
                    }
                } label: { selectLabel("\(info.len)") }
                .accessibilityLabel("\(info.name) length in steps")
                .accessibilityValue("\(info.len)")
            }
            labelled("Shift") {
                HStack(spacing: 2) {
                    Button("−") { model.shift(k, -1) }
                        .buttonStyle(KeyStyle(minWidth: 32, height: 32))
                        .accessibilityLabel("\(info.name): shift the pattern one step left")
                    Button("+") { model.shift(k, 1) }
                        .buttonStyle(KeyStyle(minWidth: 32, height: 32))
                        .accessibilityLabel("\(info.name): shift the pattern one step right")
                }
            }
            Spacer(minLength: 0)
            labelled("Gate") {
                Menu {
                    Picker("Gate", selection: Binding(get: { Int((info.gate * 100).rounded()) }, set: { model.setGate(k, Double($0) / 100) })) {
                        ForEach(Array(stride(from: 25, through: 100, by: 5)), id: \.self) { Text("\($0)%").tag($0) }
                    }
                } label: { selectLabel("\(Int((info.gate * 100).rounded()))%") }
                .accessibilityLabel("\(info.name) gate time")
                .accessibilityValue("\(Int((info.gate * 100).rounded())) percent")
            }
            Button { showMix = true } label: { Image(systemName: "slider.horizontal.3") }
                .buttonStyle(KeyStyle(on: mix.output != .internal, minWidth: 32, height: 32))
                .accessibilityLabel("\(info.name) mix and output")
                .popover(isPresented: $showMix) {
                    LaneMixView(model: model, k: k)
                        .frame(minWidth: 280)
                        .modifier(PopoverOnPhones())
                }
        }
    }

    private var source: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(info.sourceTag)
                .dtFont(.key, 9).textCase(.uppercase).tracking(1.4)
                .foregroundStyle(Theme.ground)
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(color)
            (Text(info.sourceText).foregroundColor(Theme.print) + Text(info.sourceNote).foregroundColor(Theme.soft))
                .dtFont(.mono, 11, relativeTo: .caption)
                .lineLimit(2)
        }
    }

    private func labelled<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 6) {
            Text(title).dtFont(.key, 11, relativeTo: .caption).textCase(.uppercase).tracking(1).foregroundStyle(Theme.soft)
            content()
        }
    }

    private func selectLabel(_ text: String) -> some View {
        HStack(spacing: 6) {
            Text(text).dtFont(.monoBold, 12).monospacedDigit()
            Image(systemName: "arrowtriangle.down.fill").font(.system(size: 7))
        }
        .foregroundStyle(Theme.print)
        .padding(.horizontal, 8)
        .frame(minHeight: 32)
        .background(Theme.deep)
    }
}

/// A lane's volume, pan and output (the AU's lane parameters).
struct LaneMixView: View {
    @ObservedObject var model: SequencerModel
    let k: Int

    var body: some View {
        let m = model.mix[k], name = LANES[k].def.name
        VStack(alignment: .leading, spacing: 14) {
            Text(name).dtTitle(20).foregroundStyle(Theme.laneColor(k))
            Fader(label: "Volume", value: "\(Int((m.gain * 100).rounded()))%",
                  amount: Binding(get: { Double(m.gain) }, set: { model.setGain(k, Float($0)) }), range: 0...2, step: 0.01)
            Fader(label: "Pan", value: panText(m.pan),
                  amount: Binding(get: { Double(m.pan) }, set: { model.setPan(k, Float($0)) }), range: -1...1, step: 0.01)
            VStack(alignment: .leading, spacing: 6) {
                Text("Output").dtFont(.key, 13).textCase(.uppercase).tracking(1)
                Segmented(options: [DTLaneOutput.internal, .MIDI, .both], selection: m.output,
                          title: { $0 == .internal ? "Voice" : $0 == .MIDI ? "MIDI" : "Both" },
                          pick: { model.setOutput(k, $0) })
                Text("MIDI goes out on channel \(k + 1)\(isDrum(k) ? ", every hit as C3 (48)" : "").").dtNote(10)
            }
        }
        .padding(16)
        .background(Theme.ground)
        .preferredColorScheme(.dark)
    }

    private func panText(_ p: Float) -> String {
        let v = Int((abs(p) * 100).rounded())
        return v == 0 ? "C" : p < 0 ? "L\(v)" : "R\(v)"
    }
}

/// Popovers stay popovers on phones and in small AU windows (iOS 16.4+), instead of becoming sheets.
struct PopoverOnPhones: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.4, *) {
            content.presentationCompactAdaptation(.popover)
        } else {
            content
        }
    }
}
