import AudioToolbox
import DiceSequencer
import Foundation

/// The sequencer side of the app and the extension: owns the Workspace (session, pattern bank,
/// undo/redo, checkpoint), hands each new pattern to the audio unit and keeps the AU's saved document
/// up to date. Main thread only (the Session is not thread-safe). The one place that knows what a user
/// action touches, as js/app.js on the web.
///
/// The audio unit and the session agree on three things, kept in step here:
/// - the pattern (setPattern, after every change; a slot switch waits for the bar line, see DTPattern.h),
/// - the document saved in the host project (documentData; documentHandler brings restored ones back),
/// - each lane's mute: the session's `muted` and the lane's Mute parameter. A change in the session
///   sets the parameter; a host moving the parameter (automation, a controller) mutes the lane in the
///   session, without an undo step. The kernel applies the parameter at once, the pattern follows.
///
/// The playhead lives in its own object (`clock`), so the 30 Hz updates redraw the playhead only.
final class SequencerModel: ObservableObject {
    /// Every lane as the views show it, rebuilt after every change (unchanged lanes compare equal).
    @Published private(set) var lanes: [LaneInfo] = []
    /// Goes up after every change to the session (views that read the session directly follow it).
    @Published private(set) var revision = 0
    @Published private(set) var steps = 16
    @Published private(set) var isPlaying = false
    @Published private(set) var followsHost = false
    @Published var bpm: Double = 136 {
        didSet {
            guard !isSyncing, isConnected, bpm != oldValue else { return }
            workspace.edit(key: "bpm") { session.bpm = bpm }
            changed()
        }
    }
    /// % of lanes with a random rhythm (the rest get world rhythms); applies from the next roll
    @Published var rnd: Double = 60 {
        didSet {
            guard !isSyncing, isConnected, rnd != oldValue else { return }
            session.rnd = rnd
            changed()
        }
    }
    /// microtonal scales allowed; applies from the next roll
    @Published var micro = true {
        didSet {
            guard !isSyncing, isConnected, micro != oldValue else { return }
            session.micro = micro
            changed()
        }
    }

    /// pattern slots
    @Published private(set) var activeSlot = 0
    @Published private(set) var storedSlots = Set<Int>()
    /// a slot picked while playing, heard from the next bar line (shown until then) ...
    @Published private(set) var waitingSlot: Int?
    /// ... and the slot heard until then
    @Published private(set) var heardSlot: Int?

    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published private(set) var hasCheckpoint = false
    @Published private(set) var userPresets: [AUAudioUnitPreset] = []
    /// a short note on the last action ("Stored in pattern 3"), like the web app's toast
    @Published private(set) var message: String?

    /// The mix: the AU's parameters, polled so host automation shows (render-thread changes reach no observer).
    @Published private(set) var mix: [LaneMix] = Array(repeating: LaneMix(), count: Int(DT_LANE_COUNT))
    @Published private(set) var masterGain: Float = 0.8

    let workspace = Workspace()
    let clock = PlayheadClock()
    let dice = DiceRoller()
    var session: Session { workspace.session }
    var factoryPresets: [AUAudioUnitPreset] { unit?.factoryPresets ?? [] }

    /// After every change that should be saved (the app writes its state file from this).
    var onDocumentChange: (() -> Void)?

    private var unit: DTAudioUnit?
    private var timer: Timer?
    private var isSyncing = false
    private var savePending = false
    private var lastPlayhead = -1
    private var messageClear: DispatchWorkItem?

    /// Starts from the AU's document (a restored host project or app state) or a fresh roll.
    func connect(to unit: DTAudioUnit) {
        self.unit = unit
        workspace.start(unit.documentData.flatMap(SequencerDocument.fromJSON))
        unit.documentHandler = { [weak self] change, data in self?.receive(change, data) }
        changed(immediate: true)
        refreshUserPresets()
        pollMix()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.poll() }
    }

    deinit { timer?.invalidate() }

    /// Connected to the audio unit and started (rolled or restored): until then the session has no scale
    /// and no lanes, so every action that edits it waits for this.
    var isConnected: Bool { unit != nil && session.ctx != nil && !session.tracks.isEmpty }

    /* ------------------------------ dice ------------------------------ */

    /// New scale, root and patterns.
    func roll() {
        guard isConnected else { return }
        workspace.edit { session.roll() }
        changed()
    }

    /// The die tumbles, then rolls (every die key and the D shortcut).
    func rollDice(reduceMotion: Bool) {
        guard isConnected else { return }
        dice.roll(reduceMotion: reduceMotion) { [weak self] in self?.roll() }
    }

    /// New rhythms and notes, the scale stays.
    func regenerate() {
        guard isConnected else { return }
        workspace.edit { session.regenerate() }
        changed()
    }

    func rerollTrack(_ k: Int) {
        guard isConnected else { return }
        workspace.edit { session.rerollTrack(k) }
        changed()
    }

    /// Pattern length (16, 32, 64, 128).
    func setMaster(_ n: Int) {
        guard isConnected else { return }
        guard workspace.tryEdit({ session.setMaster(n) }) else { return }
        changed()
    }

    /* --------------------------- lane edits --------------------------- */

    /// A tap on a step: a note goes, an empty or held step gets a one-step note.
    func toggleStep(_ k: Int, _ i: Int) {
        guard isConnected else { return }
        workspace.edit { session.toggleStep(k, i) }
        changed()
    }

    /// The note under step i of lane k (itself, or the note holding it), -1 if none.
    func owner(_ k: Int, _ i: Int) -> Int {
        guard isConnected else { return -1 }
        let tr = session.tracks[k]
        return i >= 0 && i < tr.len ? ownerOf(tr, i) : -1
    }

    /// Dragging note `own` to step j: its length follows (one undo step per note dragged).
    func drag(_ k: Int, note own: Int, to j: Int) {
        guard isConnected else { return }
        let tr = session.tracks[k]
        guard j >= 0, j < tr.len, isNote(tr, own) else { return }
        setDur(k, own, dragDur(tr, own, j))
    }

    /// Note `own` one step longer (+1) or shorter (-1).
    func nudgeDur(_ k: Int, note own: Int, by d: Int) {
        guard isConnected else { return }
        let tr = session.tracks[k]
        guard own >= 0, own < tr.len, isNote(tr, own) else { return }
        setDur(k, own, effDur(tr, own) + d)
    }

    private func setDur(_ k: Int, _ own: Int, _ d: Int) {
        guard workspace.tryEdit(key: "dur:\(k):\(own)", { session.setDur(k, own, d) }) else { return }
        changed()
    }

    /// The lane's pattern one step right (+1) or left (-1) inside its loop.
    func shift(_ k: Int, _ d: Int) {
        guard isConnected else { return }
        guard workspace.tryEdit(key: "shift:\(k)", { session.rotateTrack(k, d) }) else { return }
        changed()
    }

    func setTrackLen(_ k: Int, _ n: Int) {
        guard isConnected else { return }
        guard workspace.tryEdit(key: "len:\(k)", { session.setTrackLen(k, n) }) else { return }
        changed()
    }

    func setGate(_ k: Int, _ v: Double) {
        guard isConnected else { return }
        workspace.edit(key: "gate:\(k)") { session.setGate(k, v) }
        changed()
    }

    func toggleMute(_ k: Int) {
        guard isConnected else { return }
        workspace.edit { session.toggleMute(k) }
        changed()
    }

    func toggleSolo(_ k: Int) {
        guard isConnected else { return }
        workspace.edit { session.toggleSolo(k) }
        changed()
    }

    /// M ALL / S ALL on a pane.
    func toggleGroup(_ group: LaneGroup, _ flag: MixFlag) {
        guard isConnected else { return }
        workspace.edit { session.toggleGroup(group, flag) }
        changed()
    }

    func groupState(_ group: LaneGroup, _ flag: MixFlag) -> Session.GroupState {
        session.tracks.isEmpty ? .none : session.groupState(group, flag)
    }

    /* ---------------------------- transport --------------------------- */

    /// Internal transport (the standalone app, or a host without a transport).
    func togglePlay() {
        guard let unit, !followsHost else { return }
        unit.internalTransportPlaying.toggle()
        poll()
    }

    /* -------------------------- pattern slots ------------------------- */

    /// While playing, the new slot waits for the next bar line; picking the slot you came from again
    /// switches back (so the wait is cancelled).
    func selectSlot(_ i: Int) {
        guard isConnected else { return }
        let from = workspace.activeSlot
        guard workspace.selectSlot(i) else { return }
        if !isPlaying || i == heardSlot {
            waitingSlot = nil
            heardSlot = nil
        } else {
            if heardSlot == nil { heardSlot = from }
            waitingSlot = i
        }
        changed()
    }

    func storeSlot() {
        guard isConnected else { return }
        workspace.storeActive()
        changed()
        show("Stored in pattern \(workspace.activeSlot + 1)")
    }

    /* ------------------- undo, temporary save, reload ------------------ */

    func undo() {
        guard isConnected else { return }
        waitingSlot = nil
        heardSlot = nil
        show(workspace.undo() ? "Undone" : "Nothing to undo")
        changed(immediate: true)
    }

    func redo() {
        guard isConnected else { return }
        waitingSlot = nil
        heardSlot = nil
        show(workspace.redo() ? "Redone" : "Nothing to redo")
        changed(immediate: true)
    }

    func saveCheckpoint() {
        guard isConnected else { return }
        workspace.saveCheckpoint()
        changed()
        show("Saved · Reload brings this back")
    }

    func reloadCheckpoint() {
        guard isConnected else { return }
        show(workspace.reloadCheckpoint() ? "Reloaded the saved state" : "Nothing saved yet")
        changed(immediate: true)
    }

    /* ------------------------------ presets ---------------------------- */

    func loadPreset(_ preset: AUAudioUnitPreset) {
        unit?.currentPreset = preset   // the AU hands the pattern back through documentHandler
        if preset.number < 0 { show("Loaded “\(preset.name)”") }
    }

    /// A user preset: the whole state (pattern, bank, mix), kept by the audio unit's preset store.
    func saveUserPreset(named name: String) {
        guard let unit, !name.isEmpty else { return }
        flushDocument()
        let preset = AUAudioUnitPreset()
        preset.name = name
        preset.number = (unit.userPresets.map(\.number).min() ?? 0) - 1
        do {
            try unit.saveUserPreset(preset)
            refreshUserPresets()
            show("Saved preset “\(name)”")
        } catch {
            show("Could not save the preset")
        }
    }

    func deleteUserPreset(_ preset: AUAudioUnitPreset) {
        try? unit?.deleteUserPreset(preset)
        refreshUserPresets()
    }

    /* -------------------------------- mix ------------------------------ */

    func setGain(_ k: Int, _ v: Float) {
        guard let unit, mix[k].gain != v else { return }
        unit.setGain(v, forLane: k)
        mix[k].gain = v
        onDocumentChange?()
    }

    func setPan(_ k: Int, _ v: Float) {
        guard let unit, mix[k].pan != v else { return }
        unit.setPan(v, forLane: k)
        mix[k].pan = v
        onDocumentChange?()
    }

    func setOutput(_ k: Int, _ output: DTLaneOutput) {
        guard let unit else { return }
        unit.setOutput(output, forLane: k)
        mix[k].output = output
        onDocumentChange?()
    }

    func setMasterGain(_ v: Float) {
        guard let p = unit?.parameterTree?.parameter(withAddress: DTParameterAddress.masterGain.rawValue), masterGain != v else { return }
        p.value = v
        masterGain = v
        onDocumentChange?()
    }

    /// Every lane's output at once (the per-lane Output parameters; hosts can set them one by one).
    /// Saved with the mix; MIDI goes out on channel = lane + 1.
    func setAllOutputs(_ output: DTLaneOutput) {
        for k in 0..<Int(DT_LANE_COUNT) { unit?.setOutput(output, forLane: k) }
        pollMix()
        onDocumentChange?()
        show(output == .internal ? "All lanes: built-in voices" : output == .MIDI ? "All lanes: MIDI out" : "All lanes: voices and MIDI")
    }

    /// The output all lanes share, or nil when they differ.
    var commonOutput: DTLaneOutput? {
        let modes = Set(mix.map(\.output.rawValue))
        return modes.count == 1 ? DTLaneOutput(rawValue: modes.first!) : nil
    }

    /* --------------------------- import / export ------------------------ */

    /// The session as web snapshot JSON (v2), for the web app.
    func snapshotJSON() -> String? {
        session.snapshot().flatMap { String(data: $0.json(), encoding: .utf8) }
    }

    /// A web snapshot (JSON) into the active slot, undoably.
    func loadSnapshotJSON(_ text: String) {
        guard isConnected else { return }
        guard let s = Snapshot.fromJSON(Data(text.utf8)), workspace.load(s) else {
            show("That is not a DiceTherapy pattern")
            return
        }
        changed(immediate: true)
        show("Pattern loaded")
    }

    func show(_ text: String) {
        message = text
        messageClear?.cancel()
        let clear = DispatchWorkItem { [weak self] in self?.message = nil }
        messageClear = clear
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: clear)
    }

    /// Writes the document into the audio unit now (before a preset save; otherwise it is coalesced).
    func flushDocument() {
        savePending = false
        unit?.documentData = workspace.document?.json()
    }

    /* ------------------------------ private ----------------------------- */

    /// From a host restoring its project, a user preset (a whole document) or a factory preset (a pattern).
    private func receive(_ change: DTDocumentChange, _ data: Data) {
        switch change {
        case .restore:
            pollMix()   // a state brings its mix too
            guard let doc = SequencerDocument.fromJSON(data) else { return }
            if doc == workspace.document { return }   // already there (state set before connect)
            workspace.start(doc)
            waitingSlot = nil
            heardSlot = nil
        case .loadPattern:
            guard let s = Snapshot.fromJSON(data), workspace.load(s) else { return }
            show("Loaded preset")
        @unknown default:
            return
        }
        changed(immediate: true)
    }

    /// After every change: the pattern to the AU, the lanes' mute parameters, the published state, and
    /// (coalesced) the saved document. immediate: the pattern takes over on the next step even if it is
    /// a new section (undo, presets); otherwise a new section (slot switch) waits for the bar line.
    private func changed(immediate: Bool = false) {
        pushPattern(startOnBar: !immediate)
        syncMuteParameters()
        syncPublished()
        if !savePending {
            savePending = true
            DispatchQueue.main.async { [weak self] in
                guard let self, self.savePending else { return }
                self.flushDocument()
                self.onDocumentChange?()
            }
        }
    }

    private func pushPattern(startOnBar: Bool) {
        guard let unit, !session.tracks.isEmpty else { return }
        var pattern = session.makePattern(section: workspace.section, startOnBar: startOnBar)
        withUnsafeBytes(of: &pattern) { unit.setPattern($0.baseAddress!, size: UInt($0.count)) }
    }

    private func syncPublished() {
        isSyncing = true
        defer { isSyncing = false }
        let newLanes = session.tracks.indices.map { LaneInfo(session: session, lane: $0) }
        if lanes != newLanes { lanes = newLanes }
        revision &+= 1
        steps = session.steps
        if bpm != session.bpm { bpm = session.bpm }
        if rnd != session.rnd { rnd = session.rnd }
        if micro != session.micro { micro = session.micro }
        activeSlot = workspace.activeSlot
        let stored = Set((0..<PatternBank.slotCount).filter(workspace.slotIsStored))
        if storedSlots != stored { storedSlots = stored }
        canUndo = workspace.canUndo
        canRedo = workspace.canRedo
        hasCheckpoint = workspace.hasCheckpoint
    }

    private func muteParameter(_ k: Int) -> AUParameter? { unit?.parameter(forLane: k, field: .mute) }

    private func syncMuteParameters() {
        for k in session.tracks.indices {
            guard let p = muteParameter(k) else { continue }
            let v: AUValue = session.tracks[k].muted ? 1 : 0
            if p.value != v { p.value = v }
        }
    }

    /// A host moved a Mute parameter (automation arrives on the render thread, so it is polled here).
    private func pollMuteParameters() {
        var moved = false
        for k in session.tracks.indices {
            guard let p = muteParameter(k) else { continue }
            let muted = p.value >= 0.5
            if session.tracks[k].muted != muted {
                session.tracks[k].muted = muted
                moved = true
            }
        }
        if moved { changed() }
    }

    /// Volume, pan and output of every lane and the master volume, from the AU (only published when moved).
    private func pollMix() {
        guard let unit else { return }
        let now = (0..<Int(DT_LANE_COUNT)).map { k in
            LaneMix(gain: unit.gain(forLane: k), pan: unit.pan(forLane: k), output: unit.output(forLane: k))
        }
        if now != mix { mix = now }
        if let p = unit.parameterTree?.parameter(withAddress: DTParameterAddress.masterGain.rawValue), p.value != masterGain {
            masterGain = p.value
        }
    }

    private func refreshUserPresets() { userPresets = unit?.userPresets ?? [] }

    private func poll() {
        guard let unit else { return }
        let step = unit.playheadStep
        clock.set(step)
        if followsHost != unit.followsHostTransport { followsHost = unit.followsHostTransport }
        let playing = followsHost ? step >= 0 : unit.internalTransportPlaying
        if isPlaying != playing { isPlaying = playing }
        // the waiting slot is heard once the playhead crosses a bar line (or the transport stops)
        if waitingSlot != nil, !playing || (step >= 0 && lastPlayhead >= 0 && (step / 16 != lastPlayhead / 16 || step < lastPlayhead)) {
            waitingSlot = nil
            heardSlot = nil
        }
        lastPlayhead = step
        pollMuteParameters()
        pollMix()
    }
}

/// One lane's mix (the AU's lane parameters).
struct LaneMix: Equatable {
    /// linear, 0..2
    var gain: Float = 1
    /// -1 left .. 1 right
    var pan: Float = 0
    var output: DTLaneOutput = .internal
}

/// The pattern step heard now (-1 when stopped), polled from the AU's atomic playhead. Only the
/// playhead overlays observe it.
final class PlayheadClock: ObservableObject {
    @Published private(set) var step = -1

    func set(_ s: Int) { if step != s { step = s } }
}
