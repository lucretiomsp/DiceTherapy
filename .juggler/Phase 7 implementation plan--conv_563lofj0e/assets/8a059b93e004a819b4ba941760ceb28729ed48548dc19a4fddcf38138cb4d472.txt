import AudioToolbox
import DiceSequencer
import SwiftUI
import UIKit

/// Pattern settings (controls-view.js): pattern length, tempo (the host's when it has a transport),
/// rhythm source, microtonal scales, master volume.
struct ControlsPanel: View {
    @ObservedObject var model: SequencerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // side by side when there is room, else the keys under the title
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    patternLenTitle
                    Spacer(minLength: 0)
                    patternLenKeys
                }
                VStack(alignment: .leading, spacing: 8) {
                    patternLenTitle
                    patternLenKeys
                }
            }
            if model.followsHost {
                HStack {
                    Text("Tempo").dtFont(.key, 13).textCase(.uppercase).tracking(1)
                    Spacer()
                    Text("from the host").dtNote(12)
                }
            } else {
                Fader(label: "Tempo", value: "\(Int(model.bpm)) BPM", amount: $model.bpm, range: 70...170)
            }
            Fader(label: "Rhythm source", value: "\(Int(model.rnd))% random · \(100 - Int(model.rnd))% world",
                  amount: $model.rnd, range: 0...100, step: 5)
            Toggle(isOn: $model.micro) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Microtonal scales").dtFont(.key, 15)
                    Text("24-TET maqams, Partch JI").dtNote(11)
                }
            }
            .tint(Theme.go)
            Fader(label: "Master volume", value: "\(Int((model.masterGain * 100).rounded()))%",
                  amount: Binding(get: { Double(model.masterGain) }, set: { model.setMasterGain(Float($0)) }),
                  range: 0...1, step: 0.01)
            Button {
                guard let code = coypuCode(model.session) else { return }
                UIPasteboard.general.string = code
                model.show("Coypu code copied")
            } label: { Text("Copy as Coypu") }
            .buttonStyle(TextKeyStyle())
            .accessibilityHint("Copies the pattern as a Coypu (Pharo) script")
        }
    }

    private var patternLenTitle: some View {
        Text("Pattern len").dtTitle(18).lineLimit(1).fixedSize()
    }

    private var patternLenKeys: some View {
        Segmented(options: MASTERS, selection: model.steps, title: { "\($0)" }, pick: { model.setMaster($0) })
            .fixedSize()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Pattern length in steps")
    }
}

/// The iOS side of the web's MIDI panel: where every lane's notes go (built-in voice, MIDI, both),
/// how MIDI goes out, presets, and the web app's JSON through the clipboard.
struct OutputPanel: View {
    @ObservedObject var model: SequencerModel
    /// where MIDI goes from here: the app's virtual source, or the host's routing
    let midiDestination: String
    /// the app's MIDI port menus (notes, clock); nil in a host, which routes MIDI itself
    var ports: MIDIPortSettings?
    @State private var naming = false
    @State private var presetName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Output").dtTitle(20).accessibilityAddTraits(.isHeader)
            HStack(spacing: 10) {
                Text("All lanes").dtFont(.key, 13).textCase(.uppercase).tracking(1)
                Spacer(minLength: 0)
                Segmented(options: [DTLaneOutput.internal, .MIDI, .both], selection: model.commonOutput,
                          title: { $0 == .internal ? "Voices" : $0 == .MIDI ? "MIDI" : "Both" },
                          pick: { model.setAllOutputs($0) })
            }
            if model.commonOutput == nil {
                Text("Lanes differ: set each one with its mix key.").dtNote(11)
            }
            if let ports { MIDIPortsView(settings: ports) }
            Text("MIDI: \(midiDestination). Every lane on the channel of its number, melodies 1–8, drums 9–16 (each hit C3, MIDI 48). Muted lanes, and lanes left out by a solo, send nothing. Microtones go as pitch bend, range ±2 semitones (set by RPN).")
                .dtNote(11)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                presetMenu
                Button {
                    if let json = model.snapshotJSON() {
                        UIPasteboard.general.string = json
                        model.show("Pattern copied as JSON")
                    }
                } label: { Text("Copy JSON") }
                .buttonStyle(TextKeyStyle())
                .accessibilityHint("Copies the pattern for the web app")
                Button { model.loadSnapshotJSON(UIPasteboard.general.string ?? "") } label: { Text("Paste JSON") }
                    .buttonStyle(TextKeyStyle())
                    .accessibilityHint("Loads a pattern copied from the web app into this slot")
            }
        }
        .alert("Save preset", isPresented: $naming) {
            TextField("Name", text: $presetName)
            Button("Save") { model.saveUserPreset(named: presetName.trimmingCharacters(in: .whitespaces)) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var presetMenu: some View {
        Menu {
            Section("Factory presets") {
                ForEach(model.factoryPresets, id: \.number) { p in
                    Button(p.name) { model.loadPreset(p) }
                }
            }
            if !model.userPresets.isEmpty {
                Section("My presets") {
                    ForEach(model.userPresets, id: \.number) { p in
                        Button(p.name) { model.loadPreset(p) }
                    }
                }
                Menu("Delete preset") {
                    ForEach(model.userPresets, id: \.number) { p in
                        Button(p.name, role: .destructive) { model.deleteUserPreset(p) }
                    }
                }
            }
            Button { presetName = ""; naming = true } label: { Label("Save as preset…", systemImage: "square.and.arrow.down") }
        } label: {
            Text("Presets")
        }
        .buttonStyle(TextKeyStyle())
    }
}

/// The standalone app's MIDI ports (the web's MIDI out and Clock out menus): where the notes go, and where the
/// MIDI clock goes, if anywhere.
struct MIDIPortsView: View {
    @ObservedObject var settings: MIDIPortSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            row("Notes to", selection: $settings.notes, choices: [.virtualSource] + settings.ports.map { .port($0.id) })
            row("Clock out", selection: $settings.clock,
                choices: [.off, .virtualSource] + settings.ports.map { .port($0.id) })
            Text("Clock: 24 ppqn with Play and Stop. Start goes out on a bar line, so switching it on while playing joins at the next bar. Other apps also find the notes on the virtual source “\(settings.sourceName)”.")
                .dtNote(11)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ title: String, selection: Binding<MIDIPortSettings.Choice>,
                     choices: [MIDIPortSettings.Choice]) -> some View {
        HStack(spacing: 10) {
            Text(title).dtFont(.key, 13).textCase(.uppercase).tracking(1).fixedSize()
            Spacer(minLength: 0)
            Menu {
                Picker(title, selection: selection) {
                    ForEach(choices, id: \.self) { c in Text(settings.label(c)).tag(c) }
                }
            } label: {
                Text(settings.label(selection.wrappedValue)).lineLimit(1).truncationMode(.middle)
            }
            .buttonStyle(TextKeyStyle())
            .accessibilityLabel(title)
            .accessibilityValue(settings.label(selection.wrappedValue))
        }
    }
}
