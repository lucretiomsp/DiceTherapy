import DiceSequencer
import SwiftUI
import UIKit

/// The whole UI, shared by the app and the extension. Landscape-first: the wide layout is the main design
/// (the iPhone app runs in landscape only), and the others cover what a host or an iPad window may give:
/// - wide (≥ 640 pt: every iPhone in landscape, even the SE; iPad; the AU's preferred 960 × 540): a sidebar
///   like the web's desktop layout (transport, hero, slots, settings, output) beside the scrolling lanes;
/// - compact (narrow: iPad portrait split view, AUM's small windows): a top strip and a switch between
///   Lanes and Setup;
/// - strip (< 260 pt high: Loopy Pro widgets, docked AU views): transport, die and slots only.
struct MainView: View {
    @ObservedObject var model: SequencerModel
    /// where MIDI goes: the app's virtual source, or the host's routing
    let midiDestination: String
    /// the app's MIDI port menus; nil in a host
    var ports: MIDIPortSettings? = nil
    /// an error from the app's audio engine, shown on top; nil when all is well
    var status: String?

    @State private var tab = Tab.lanes
    @State private var showInfo = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Tab: String, CaseIterable { case lanes = "Lanes", setup = "Setup" }

    /// low enough for an iPhone SE in landscape (667 pt); notched phones lose ~50–60 pt a side to the safe area
    static let wideWidth: CGFloat = 640
    static let stripHeight: CGFloat = 260

    var body: some View {
        GeometryReader { geo in
            Group {
                if model.lanes.isEmpty {
                    starting   // not connected to the audio unit yet: nothing to edit
                } else if geo.size.height < Self.stripHeight {
                    strip
                } else if geo.size.width >= Self.wideWidth {
                    wide(geo.size)
                } else {
                    compact(geo.size)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
        .overlay(alignment: .bottom) { Toast(message: model.message).padding(.bottom, 16) }
        .overlay(alignment: .top) { statusBanner }
        .background(Theme.ground.ignoresSafeArea())
        .foregroundStyle(Theme.print)
        .tint(Theme.print)
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .background { shortcuts }
        .sheet(isPresented: $showInfo) { InfoSheet() }
        .onChange(of: model.message) { m in
            if let m { UIAccessibility.post(notification: .announcement, argument: m) }
        }
    }

    /* ------------------------------- layouts ------------------------------ */

    private func wide(_ size: CGSize) -> some View {
        // a narrower sidebar on phones in landscape, so the lanes keep at least 2 beats per row
        let side: CGFloat = min(360, max(size.width < 820 ? 260 : 300, size.width * 0.34))
        return HStack(alignment: .top, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    brand
                    HStack(spacing: 6) {
                        PlayKey(model: model)
                        RegenerateKey(model: model)
                    }
                    HistoryKeys(model: model)
                    Panel { HeroView(model: model, compact: side < 300) }
                    Panel { SlotsPanel(model: model) }
                    Panel { ControlsPanel(model: model) }
                    Panel { OutputPanel(model: model, midiDestination: midiDestination, ports: ports) }
                }
                .padding(14)
            }
            .frame(width: side)
            Rectangle().fill(Theme.mid).frame(width: 1)
            ScrollView {
                LanesPane(model: model, width: size.width - side - 1)
            }
        }
    }

    private func compact(_ size: CGSize) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    DieButton(dice: model.dice, size: 40) { model.rollDice(reduceMotion: reduceMotion) }
                    scaleTitle
                    Spacer(minLength: 0)
                    infoKey
                }
                HStack(spacing: 4) {
                    PlayKey(model: model, height: 40)
                    RegenerateKey(model: model, showsTitle: size.width >= 520)
                    HistoryKeys(model: model, iconsOnly: true)
                }
                Segmented(options: Tab.allCases, selection: tab, title: { $0.rawValue }, pick: { tab = $0 })
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Rectangle().fill(Theme.mid).frame(height: 1)
            ScrollView {
                switch tab {
                case .lanes:
                    LanesPane(model: model, width: size.width)
                case .setup:
                    VStack(alignment: .leading, spacing: 18) {
                        Panel { HeroView(model: model, compact: size.width < 400) }
                        Panel { SlotsPanel(model: model) }
                        Panel { ControlsPanel(model: model) }
                        Panel { OutputPanel(model: model, midiDestination: midiDestination, ports: ports) }
                    }
                    .padding(12)
                }
            }
        }
    }

    private var strip: some View {
        HStack(alignment: .center, spacing: 10) {
            DieButton(dice: model.dice, size: 48) { model.rollDice(reduceMotion: reduceMotion) }
            VStack(alignment: .leading, spacing: 6) {
                scaleTitle
                HStack(spacing: 4) {
                    PlayKey(model: model, height: 36)
                    RegenerateKey(model: model, showsTitle: false)
                    HistoryKeys(model: model, iconsOnly: true)
                }
            }
            .frame(maxWidth: 360)
            SlotsPanel(model: model, columns: 8, showHeader: false)
        }
        .padding(10)
    }

    /// Before the audio unit is connected (or when it could not be loaded: then the banner says why).
    private var starting: some View {
        VStack(spacing: 14) {
            DieShape(face: 5)
                .fill(Theme.print, style: FillStyle(eoFill: true))
                .frame(width: 56, height: 56)
            Text("Dice Therapy").dtTitle(24)
            Text(status == nil ? "Starting the audio unit…" : "The audio unit is not running.").dtNote(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    /* -------------------------------- parts ------------------------------- */

    private var brand: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Dice Therapy").dtTitle(30)
                Text("\(model.session.availableScales().count) SC scales · \(WORLD.count) Coypu rhythms").dtNote(11)
            }
            Spacer(minLength: 0)
            infoKey
        }
    }

    private var scaleTitle: some View {
        let ctx = model.session.ctx
        return VStack(alignment: .leading, spacing: 1) {
            Text(ctx.map { LET[$0.root.L] + accStr($0.root.acc) + " " + $0.scale.name } ?? "Dice Therapy")
                .dtTitle(18).lineLimit(1).minimumScaleFactor(0.6)
            Text("\(model.steps) steps · \(Int(model.bpm)) BPM\(model.followsHost ? " (host)" : "")").dtNote(10)
        }
        .accessibilityElement(children: .combine)
    }

    private var infoKey: some View {
        Button { showInfo = true } label: { Image(systemName: "info") }
            .buttonStyle(KeyStyle(minWidth: 36, height: 36))
            .accessibilityLabel("How it works")
    }

    @ViewBuilder private var statusBanner: some View {
        if let status {
            Text(status)
                .dtFont(.monoBold, 12)
                .foregroundStyle(Theme.ground)
                .padding(8)
                .frame(maxWidth: .infinity)
                .background(Theme.solo)
        }
    }

    /// A hardware keyboard: Space play/stop, D roll, R regenerate, ⌘Z undo, ⇧⌘Z redo.
    private var shortcuts: some View {
        Group {
            Button("Play or stop") { model.togglePlay() }.keyboardShortcut(.space, modifiers: [])
            Button("Roll the dice") { model.rollDice(reduceMotion: reduceMotion) }.keyboardShortcut("d", modifiers: [])
            Button("Regenerate") { model.regenerate() }.keyboardShortcut("r", modifiers: [])
            Button("Undo") { model.undo() }.keyboardShortcut("z", modifiers: .command)
            Button("Redo") { model.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

/// The web footer's notes, for reading at leisure.
struct InfoSheet: View {
    @Environment(\.dismiss) private var dismiss

    private let notes: [(String, String)] = [
        ("Notes", "Each note is weighted by its consonance with the chord, the strength of its step (root, third and fifth on the beat), stepwise voice leading and its interval against the bass. Every bar of the pattern gets a chord; 64 and 128 steps repeat a 4-bar progression."),
        ("Lengths", "The pattern (16 to 128 steps) restarts every lane when it ends. Each lane loops on its own length, 3 to 64 steps, so lanes can drift against each other; a note that repeats over several chords is chosen to fit all of them. Lanes that match the pattern length follow it when you change it."),
        ("Durations", "Each note lasts a number of steps, at most until the next note of its lane, so lanes stay monophonic. Tap a step to switch it. Touch and hold a note, then drag right to hold it longer or back to shorten it (VoiceOver: the Longer and Shorter actions). Tap a held step to start a new note there. Shift − and + move a lane's whole pattern one step left or right inside its loop. Gate is the share of the length that sounds."),
        ("Notation", "C4 = MIDI 60. ↑ ↓ raise or lower a quarter tone. Partch notes show cents from 12-TET."),
        ("Mix and output", "The slider key on each lane sets its volume, pan and output: the built-in voice, MIDI, or both. Every lane goes out on the MIDI channel of its own number: melodies on 1 to 8, drums on 9 to 16, each drum always as C3 (MIDI 48). Muted lanes, and lanes left out by a solo (S), send nothing. M ALL and S ALL mute or solo a whole pane. Microtones are sent as pitch bend, with the bend range set to ±2 semitones by RPN. In a host, volume, pan and mute can be automated."),
        ("Patterns", "16 slots, each holding all 16 tracks; scale, root, tempo, pattern length and chords are shared by all of them. Pick a slot to switch: the one you leave is saved first, an empty one starts as a copy, and while playing the new slot is heard from the next bar line (pick the playing slot again to go back). Store keeps the playing slot now. Notes from a slot made under another scale move to the nearest note of the current one."),
        ("Undo, Save, Reload", "Undo steps back through the last 50 changes, Redo steps forward again; a drag, a tempo move or a run of shifts counts as one. Save keeps the playing slot and the scale, root and tempo as they are now, until the next Save; Reload goes back to it, and can be undone. Everything is saved with the host project (or by the app)."),
        ("Keys", "With a keyboard: Space play/stop · D roll · R regenerate · ⌘Z undo · ⇧⌘Z redo."),
        ("Sources", "Scales: SuperCollider Scale.directory. Rhythms: the world rhythms of Coypu, random ones follow randomTrigsWithProbability:."),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(notes, id: \.0) { title, text in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title).dtTitle(18).accessibilityAddTraits(.isHeader)
                            Text(text).dtFont(.mono, 13).foregroundStyle(Theme.print).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(16)
            }
            .background(Theme.ground)
            .navigationTitle("Dice Therapy")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
        .preferredColorScheme(.dark)
    }
}
