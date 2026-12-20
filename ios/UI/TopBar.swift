import SwiftUI

/// Play / Stop: the internal transport, or the host's state when the host has a transport (then the
/// host's own play key starts it).
struct PlayKey: View {
    @ObservedObject var model: SequencerModel
    var height: CGFloat = 44

    var body: some View {
        if model.followsHost {
            HStack(spacing: 6) {
                Image(systemName: model.isPlaying ? "play.fill" : "stop.fill")
                Text(model.isPlaying ? "Host playing" : "Host stopped")
            }
            .dtFont(.key, 13).textCase(.uppercase).tracking(1)
            .foregroundStyle(model.isPlaying ? Theme.ground : Theme.soft)
            .padding(.horizontal, 12)
            .frame(minHeight: height)
            .background(model.isPlaying ? Theme.go : Theme.deep)
            .accessibilityElement(children: .combine)
        } else {
            Button { model.togglePlay() } label: {
                HStack(spacing: 8) {
                    Image(systemName: model.isPlaying ? "stop.fill" : "play.fill")
                    Text(model.isPlaying ? "Stop" : "Play")
                }
                .dtFont(.title, 18).textCase(.uppercase).tracking(1)
                .frame(maxWidth: .infinity, minHeight: height)
                .foregroundStyle(Theme.ground)
                .background(model.isPlaying ? Theme.go : Theme.print)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(model.isPlaying ? .isSelected : [])
        }
    }
}

/// Undo, Redo, Save, Reload (header-view.js; Redo is new on iOS).
struct HistoryKeys: View {
    @ObservedObject var model: SequencerModel
    /// icons only (small windows)
    var iconsOnly = false

    var body: some View {
        HStack(spacing: 4) {
            Button { model.undo() } label: { key("Undo", "arrow.uturn.backward") }
                .disabled(!model.canUndo)
                .accessibilityLabel("Undo the last change")
            Button { model.redo() } label: { key("Redo", "arrow.uturn.forward") }
                .disabled(!model.canRedo)
                .accessibilityLabel("Redo")
            Button { model.saveCheckpoint() } label: { key("Save", "tray.and.arrow.down") }
                .accessibilityLabel("Save the current state for Reload")
            Button { model.reloadCheckpoint() } label: { key("Reload", "arrow.counterclockwise") }
                .disabled(!model.hasCheckpoint)
                .accessibilityLabel("Reload the saved state")
        }
        .buttonStyle(TextKeyStyle())
    }

    @ViewBuilder private func key(_ title: String, _ icon: String) -> some View {
        if iconsOnly { Image(systemName: icon) } else { Text(title) }
    }
}

/// Regenerate: new rhythms and notes, the scale stays.
struct RegenerateKey: View {
    @ObservedObject var model: SequencerModel
    var showsTitle = true

    var body: some View {
        Button { model.regenerate() } label: {
            HStack(spacing: 8) {
                DiceIcon(size: 18)
                if showsTitle { Text("Regenerate") }
            }
        }
        .buttonStyle(TextKeyStyle())
        .accessibilityLabel("Regenerate rhythms and notes, keep the scale")
    }
}

/// The short note on the last action, at the bottom (toast.js).
struct Toast: View {
    let message: String?

    var body: some View {
        Group {
            if let message {
                Text(message)
                    .dtFont(.monoBold, 12)
                    .foregroundStyle(Theme.ground)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Theme.print)
                    .transition(.opacity)
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .animation(.easeOut(duration: 0.2), value: message)
        .allowsHitTesting(false)
    }
}
