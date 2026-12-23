import AppKit
import Combine
import JamSessionCore
import SwiftUI

/// One document window's state: playback, waveforms, selection, and edits
/// to the session (each undoable).
@MainActor
final class SessionController: ObservableObject {
    let document: SessionDocument
    let packageURL: URL?
    var undoManager: UndoManager?

    @Published private(set) var player: Player?
    /// A message that pops up over the timeline. Unless it's progress (ending
    /// in "…"), it goes away by itself after a few seconds.
    @Published private(set) var status = "" {
        didSet {
            statusClear?.cancel()
            guard !status.isEmpty, !status.hasSuffix("…") else { return }
            let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.status = "" } }
            statusClear = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5 + Double(status.count) / 40, execute: work)
        }
    }
    private var statusClear: DispatchWorkItem?
    /// The active song: the one the playhead's in (kept up to date by
    /// updateActiveSong as the playhead moves). Songs aren't selected.
    @Published private(set) var activeSongID: String? {
        didSet { if oldValue != activeSongID { updateFocus(); timeline?.needsDisplay = true } }
    }
    /// "Song override": the track headers and the track editor show
    /// and change the active song's own settings (else the whole session's).
    @Published var overrideSongs = false
    /// A span of the timeline, dragged out in the lanes: playing starts at its
    /// start and stops (or loops) at its end; Add makes a song of it.
    @Published var timeSelection: Range<Double>? { didSet { updateFocus(); timeline?.needsDisplay = true } }
    /// Play loops in the timeline selection, or else the active song.
    @Published var loop = false { didSet { updateFocus() } }
    @Published var showPublish = false
    @Published var showSessionSettings = false
    /// The selected track's EQ details pop-up. Closing it makes the window
    /// key again (the pop-up took the keys, which greyed the window's controls).
    /// The selected track's compression details pop-up (it stays open while
    /// the knobs are turned; its ✕, Esc or another track closes it).
    @Published var dynamicsDetailsOpen = false
    @Published var advancedEQOpen = false {
        didSet { if oldValue && !advancedEQOpen { DispatchQueue.main.async { self.window?.makeKey() } } }
    }
    /// The timeline's vertical scroll, for the track headers to follow.
    @Published private(set) var scrollY: CGFloat = 0
    @Published var follow = false           // keep the playhead in view while playing
    /// Whether edits are the active song's own (Song override, in a song).
    var songEditing: Bool { editingSongIndex != nil }

    /// Overriding a song: its colour, outlining the track headers.
    var songOutline: Color? {
        guard let si = editingSongIndex else { return nil }
        return Color(nsColor: TimelineNSView.songColor(si, session.songs[si]))
    }
    @Published var selectedTrackID: String?
    /// Soloed tracks (playback only; not saved).
    @Published var soloed: Set<String> = [] { didSet { applyMix(); timeline?.needsDisplay = true } }
    @Published private(set) var suggesting = false
    /// The song being identified, while it's being compared.
    @Published private(set) var identifying: String?
    /// The last identification: which song, and what it sounded like.
    @Published var identified: (song: String, result: IdentifyResult)? {
        didSet { if let identified { timeline?.showIdentified(identified.song) } }   // the matches pop up from the song
    }

    /// Waveforms, per track id, per clip (nil until loaded).
    private(set) var peaks: [String: [Peaks?]] = [:]
    /// The track ids in the order the player was built with (tracks can be
    /// reordered since; the player's tracks stay put, found by id).
    private var playerTrackIDs: [String] = []
    @Published private(set) var timelineHeight: CGFloat = 0
    private(set) var duration: Double = 0
    weak var timeline: TimelineNSView?
    weak var window: NSWindow? { didSet { installKeyMonitor(); snapshotForTesting() } }

    private var cancellables: Set<AnyCancellable> = []
    private var keyMonitor: Any?
    private var clickMonitor: Any?
    private var continuousStart: Session?

    init(document: SessionDocument, packageURL: URL?) {
        self.document = document
        self.packageURL = packageURL
        document.$session
            .receive(on: DispatchQueue.main)   // (RunLoop.main waits until a drag ends)
            .sink { [weak self] _ in self?.sessionChanged() }
            .store(in: &cancellables)
        load()
    }

    isolated deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
    }

    var session: Session { document.session }

    /// Shows a message in the status line.
    func say(_ message: String) { status = message }

    private func load() {
        guard let packageURL else {
            status = "This session hasn't been saved yet."
            return
        }
        do {
            let rec = try SessionPackage.recording(session, in: packageURL)
            duration = rec.duration
            playerTrackIDs = session.tracks.map(\.id)
            player = try Player(recording: rec)
            player?.onStop = { [weak self] in
                self?.objectWillChange.send()
                self?.timeline?.needsDisplay = true
            }
            applyMix()
        } catch {
            status = "Can't play this session: \(error.localizedDescription)"
        }
        loadPeaks()
    }

    private func loadPeaks() {
        guard let packageURL else { return }
        for t in session.tracks { peaks[t.id] = Array(repeating: nil, count: t.clips.count) }
        for t in session.tracks {
            let id = t.id
            for (j, c) in t.clips.enumerated() {
                let url = packageURL.appending(path: c.file)
                Task.detached(priority: .userInitiated) {
                    let p = try? Peaks.load(url)
                    await MainActor.run { [weak self] in
                        guard let self, let n = self.peaks[id]?.count, j < n else { return }
                        self.peaks[id]?[j] = p
                        self.timeline?.needsDisplay = true
                    }
                }
            }
        }
    }

    /// The session changed (an edit, undo or redo): bring playback and the view up to date.
    private func sessionChanged() {
        objectWillChange.send()   // for the menus, which watch the controller
        applyMix()
        updateActiveSong()
        timeline?.needsDisplay = true
    }

    /// Brings playback up to date with the mix, the songs' levels and trims, and solos.
    private func applyMix() {
        // The session with its tracks in the player's order.
        var s = session
        s.tracks = playerTrackIDs.compactMap { id in session.tracks.first { $0.id == id } }
        guard s.tracks.count == playerTrackIDs.count else { return }
        var mixes = s.tracks.map(\.mix)
        if !soloed.isEmpty {
            for (i, t) in s.tracks.enumerated() where !soloed.contains(t.id) { mixes[i].mute = true }
        }
        player?.setMix(mixes, master: s.master, plan: s.mixPlan(duration: duration),
                       rescheduleNow: continuousStart == nil)
        updateFocus()
    }

    /// Tells the player the active song (whose fades it plays) and where to
    /// stop or loop: the timeline selection, or else, looping, the active song.
    private func updateFocus() {
        guard let player else { return }
        let f = activeSong.map { Player.Fades(start: $0.start, end: $0.end, fadeIn: $0.fadeIn, fadeOut: $0.fadeOut) }
        if player.fades != f { player.fades = f }
        // Playing stops at the end of the song it's in (or loops it).
        let r = timeSelection ?? activeSong.map { $0.start..<max($0.start, $0.end) }
        if player.region != r { player.region = r }
        player.loop = loop
    }

    // MARK: - Undoable edits

    /// Changes the session as one undoable action.
    func modify(_ actionName: String, _ change: (inout Session) -> Void) {
        let old = document.session
        var new = old
        change(&new)
        guard new != old else { return }
        document.session = new
        registerUndo(restoring: old, actionName)
    }

    private func registerUndo(restoring old: Session, _ actionName: String) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { c in
            MainActor.assumeIsolated {
                let current = c.document.session
                c.document.session = old
                c.registerUndo(restoring: current, actionName)
            }
        }
        undoManager.setActionName(actionName)
    }

    /// Records something done outside the session that can't be undone
    /// (publishing). Saved, not undoable; and the earlier undo steps go, as
    /// each restores a whole session from before it (undoing one would lose
    /// where the songs were published, and the IDs taken over).
    func recordIrreversible(_ change: (inout Session) -> Void) {
        change(&document.session)
        undoManager?.removeAllActions()
        if let window, let doc = NSDocumentController.shared.document(for: window) { doc.updateChangeCount(.changeDone) }
    }

    /// For changes made continuously (dragging a slider or an edge): call
    /// begin when it starts and end when it's done, to make one undo step.
    func beginContinuousEdit() {
        if continuousStart == nil { continuousStart = document.session }
    }

    func endContinuousEdit(_ actionName: String) {
        guard let old = continuousStart else { return }
        continuousStart = nil
        if old != document.session { registerUndo(restoring: old, actionName) }
        applyMix()   // trims moved by dragging take effect now
    }

    /// A change in the middle of a continuous edit (no undo step of its own).
    func update(_ change: (inout Session) -> Void) {
        change(&document.session)
    }

    // MARK: - Transport

    var isPlaying: Bool { player?.isPlaying ?? false }
    var position: Double { player?.position ?? 0 }

    func togglePlay() {
        guard let player else { return }
        if player.isPlaying {
            player.pause()
        } else {
            if let sel = timeSelection { player.seek(to: sel.lowerBound) }   // from the selection's start
            player.play()
        }
        objectWillChange.send()
    }

    func seek(to t: Double) {
        player?.seek(to: max(0, min(duration, t)))
        updateActiveSong()
        timeline?.needsDisplay = true
    }

    /// The song the playhead's in becomes the active one.
    func updateActiveSong() {
        // A hair on: seeking to a song's start can land a fraction of a sample before it.
        let id = session.songIndex(at: position + 0.001).map { session.songs[$0].id }
        if id != activeSongID { activeSongID = id }
    }

    func goToStart() { seek(to: 0) }

    /// Return: plays the timeline selection from its start, or else the active song.
    func playFromStart() {
        if let sel = timeSelection {
            seek(to: sel.lowerBound)
            if !isPlaying { togglePlay() }
        } else if let id = activeSongID {
            playSong(id)
        }
    }

    func playSong(_ id: String) {
        guard let i = session.songIndex(id) else { return }
        timeSelection = nil
        seek(to: session.songs[i].start)
        if !isPlaying { togglePlay() }
    }

    // MARK: - Songs

    var activeIndex: Int? { activeSongID.flatMap { session.songIndex($0) } }

    /// Moves the playhead to a song's start (making it the active song), and
    /// scrolls it into view.
    func goToSong(_ id: String) {
        guard let i = session.songIndex(id) else { return }
        let s = session.songs[i]
        timeSelection = nil
        seek(to: s.start)
        timeline?.reveal(s.start, s.end)
    }

    /// Tab and ⇧Tab: the playhead to the next song's start, or the previous
    /// one's (before the active song, or with none, before the playhead),
    /// zoomed to the song.
    func selectNeighbour(_ step: Int) {
        let t = position
        let i: Int?
        if step > 0 {
            i = session.songs.firstIndex { $0.start > t + 0.01 }
        } else if let a = activeIndex {
            i = a > 0 ? a - 1 : nil
        } else {
            i = session.songs.lastIndex { $0.start < t }
        }
        guard let i else { return }
        zoomToSong(session.songs[i].id)
    }

    /// ← and →: the playhead to the previous or next song start, or 5 s
    /// before a song's end (to hear it end).
    func nudgePlayhead(_ step: Int) {
        let t = position
        let marks = session.songs.flatMap { [$0.start, max($0.start, $0.end - 5)] }.sorted()
        // Playing, a press just after a mark goes on to the one before it.
        let slack = isPlaying ? 0.4 : 0.01
        let to = step > 0 ? marks.first { $0 > t + 0.01 } : marks.last { $0 < t - slack }
        guard let to else { return }
        timeSelection = nil
        seek(to: to)
        timeline?.reveal(position, position)
    }

    // MARK: - The R16 recording

    /// The R16 folders the session was imported from that are still there.
    var sourcesPresent: [URL] {
        session.sources.map { URL(filePath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Moves the R16 folders to the Trash, after asking (the session has its own copy of the audio).
    func trashSources() {
        let urls = sourcesPresent
        guard !urls.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = urls.count == 1 ? "Move the R16 recording to the Trash?" : "Move the \(urls.count) R16 recordings to the Trash?"
        alert.informativeText = urls.map { $0.path(percentEncoded: false) }.joined(separator: "\n")
            + "\n\nThis session keeps its own copy of the audio."
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        let go = { [weak self] in
            guard let self else { return }
            var failed: [String] = []
            for u in urls {
                do { try FileManager.default.trashItem(at: u, resultingItemURL: nil) }
                catch { failed.append("\(u.lastPathComponent): \(error.localizedDescription)") }
            }
            self.status = failed.isEmpty ? "Moved the R16 recording to the Trash."
                                         : "Couldn't move to the Trash: " + failed.joined(separator: "; ")
            self.objectWillChange.send()
        }
        if let window {
            alert.beginSheetModal(for: window) { r in if r == .alertFirstButtonReturn { MainActor.assumeIsolated { go() } } }
        } else if alert.runModal() == .alertFirstButtonReturn {
            go()
        }
    }

    func splitAtPlayhead() {
        let t = position
        guard let i = session.songIndex(at: t) else { status = "The playhead isn't in a song."; return }
        let id = session.songs[i].id
        var newID: String?
        modify("Split Song") { newID = $0.splitSong(id, at: t) }
        if newID == nil { status = "Too close to the song's edge to split." }
    }

    func mergeSelected() {
        guard let id = activeSongID else { return }
        modify("Merge Songs") { $0.mergeWithNext(id) }
    }

    func deleteSelected() {
        guard let id = activeSongID else { return }
        modify("Delete Song") { $0.deleteSong(id) }
    }

    /// Where Add would put a song: the longest part of the timeline selection
    /// that isn't already in a song (nil if there's none long enough).
    var addableSpan: Range<Double>? {
        timeSelection.flatMap { session.freePart(start: $0.lowerBound, end: $0.upperBound, duration: duration) }
    }

    /// A new song of the timeline selection (its part not in a song already).
    func addSongFromSelection() {
        guard let sel = timeSelection else { status = "Drag across the tracks to select where the song is."; return }
        var id: String?
        modify("Add Song") { id = $0.addSong(start: sel.lowerBound, end: sel.upperBound, duration: duration) }
        if let id { goToSong(id) } else { status = "The selection is already in a song." }
    }

    /// Plays the first or last 5 seconds of a song, to hear its fade: selects
    /// them, then plays the selection.
    func testFade(_ id: String, out: Bool) {
        guard let i = session.songIndex(id) else { return }
        let s = session.songs[i], n = min(5, s.length)
        if isPlaying { player?.pause() }
        timeSelection = out ? (s.end - n)..<s.end : s.start..<(s.start + n)
        togglePlay()
    }

    /// Every track back to the session's settings in the song, untrimmed.
    func resetTrackEdits(_ id: String) {
        guard let i = session.songIndex(id), !session.songs[i].tracks.isEmpty else { return }
        modify("Reset All Track Edits") { $0.songs[i].tracks = [:] }
    }

    func rename(_ id: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let i = session.songIndex(id) else { return }
        if session.songs[i].name == name && !session.songs[i].nameGuessed { return }
        modify("Rename Song") { s in
            s.songs[i].name = name
            s.songs[i].nameGuessed = false
        }
    }

    func confirmName(_ id: String) {
        guard let i = session.songIndex(id) else { return }
        modify("Confirm Name") { $0.songs[i].nameGuessed = false }
    }

    func setShare(_ id: String, _ on: Bool) {
        guard let i = session.songIndex(id) else { return }
        modify(on ? "Share Song" : "Don't Share Song") { $0.songs[i].share = on }
    }

    func setFingerprint(_ id: String, _ on: Bool) {
        guard let i = session.songIndex(id) else { return }
        modify(on ? "Fingerprint Song" : "Don't Fingerprint Song") { $0.songs[i].fingerprint = on }
    }

    // MARK: - The active song

    var activeSong: Session.Song? { activeIndex.map { session.songs[$0] } }

    /// Zooms to fill the view with a song (moving the playhead into it), or the active one.
    func zoomToSong(_ id: String? = nil) {
        if let id { goToSong(id) }
        guard let s = activeSong else { status = "Move the playhead into a song first."; return }
        timeline?.focus(s.start, s.end)
    }

    /// Remembers whether the song list is shown, in the session (saved, not undoable).
    func setShowSongList(_ on: Bool) {
        guard (session.showSongList ?? false) != on else { return }
        document.session.showSongList = on
        if let window, let doc = NSDocumentController.shared.document(for: window) { doc.updateChangeCount(.changeDone) }
    }

    /// Nothing selected: no track or timeline selection.
    func deselectAll() {
        timeSelection = nil
        selectTrack(nil)
    }

    func selectTrack(_ id: String?) {
        if id != selectedTrackID { advancedEQOpen = false; dynamicsDetailsOpen = false }
        selectedTrackID = id
        timeline?.needsDisplay = true
    }

    /// Clicking a track's header: selects it, or deselects
    /// it if it's already selected.
    func toggleTrack(_ id: String) { selectTrack(isSelected(track: id) ? nil : id) }

    /// Solos or unsolos the track (and its stereo partner).
    func toggleSolo(_ id: String) {
        guard let ti = session.tracks.firstIndex(where: { $0.id == id }) else { return }
        let ids = withPartner(ti).map { session.tracks[$0].id }
        if soloed.contains(id) { soloed.subtract(ids) } else { soloed.formUnion(ids) }
    }

    func setScrollY(_ y: CGFloat) { if y != scrollY { scrollY = y } }
    /// The timeline's horizontal view: where it's scrolled to, its zoom and
    /// width (for the track editor, which lines up with the active song).
    struct TimelineSpan: Equatable { var scrollX: CGFloat = 0, pointsPerSecond: Double = 0, width: CGFloat = 0 }
    @Published private(set) var timelineSpan = TimelineSpan()
    func setTimelineSpan(_ s: TimelineSpan) { if s != timelineSpan { timelineSpan = s } }
    /// Overriding a song: where it is across the visible timeline (x from its left edge).
    var editingSongXs: (left: CGFloat, right: CGFloat)? {
        guard let si = editingSongIndex else { return nil }
        let v = timelineSpan, song = session.songs[si]
        guard v.pointsPerSecond > 0 else { return nil }
        return (CGFloat(song.start * v.pointsPerSecond) - v.scrollX, CGFloat(song.end * v.pointsPerSecond) - v.scrollX)
    }
    func setTimelineHeight(_ h: CGFloat) { if h != timelineHeight { timelineHeight = h } }

    /// A track's latest peak level while playing (nil track: the master).
    func meterLevel(_ track: Int?) -> Float {
        guard let p = player else { return 0 }
        let levels = p.meters.levels
        guard let track else { return levels.last ?? 0 }
        guard session.tracks.indices.contains(track),
              let k = playerTrackIDs.firstIndex(of: session.tracks[track].id), k < levels.count - 1 else { return 0 }
        return mix(track: track).mute ? 0 : levels[k]
    }

    /// Whether a track's compressor and noise gate are acting on it now (while playing).
    func dynamicsLevels(_ track: Int) -> (input: Float, reduction: Float)? {
        guard let p = player, session.tracks.indices.contains(track),
              let k = playerTrackIDs.firstIndex(of: session.tracks[track].id) else { return nil }
        return p.dynamicsLevels(track: k)
    }

    func dynamicsActivity(_ track: Int) -> (compressing: Bool, gating: Bool) {
        guard let p = player, session.tracks.indices.contains(track), !mix(track: track).mute,
              let k = playerTrackIDs.firstIndex(of: session.tracks[track].id) else { return (false, false) }
        return p.dynamicsActivity(track: k)
    }

    /// Renames a track. Its instrument, if it was guessed from the old name, stays.
    func renameTrack(_ i: Int, to name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, session.tracks.indices.contains(i),
              withPartner(i).contains(where: { session.tracks[$0].name != name }) else { return }
        modify("Rename Track") { s in
            for t in withPartner(i) {   // a stereo pair: both halves
                s.tracks[t].instrument = s.tracks[t].shownInstrument
                s.tracks[t].name = name
            }
        }
    }

    /// Moves a track (with its stereo partner) to a new place among the
    /// tracks (before the track now at `index`; not between a pair's halves).
    func moveTrack(_ id: String, to index: Int) {
        guard let from = session.tracks.firstIndex(where: { $0.id == id }) else { return }
        let moving = withPartner(from)
        var index = index
        if let p = session.partner(index), p == index - 1 { index -= 1 }   // before a pair: its upper half
        guard !moving.contains(index), index != moving.last! + 1 else { return }
        modify("Move Track") { s in
            let before = index < s.tracks.count ? s.tracks[index].id : nil
            let ts = moving.reversed().map { s.tracks.remove(at: $0) }.reversed()
            let at = before.flatMap { b in s.tracks.firstIndex { $0.id == b } } ?? s.tracks.count
            s.tracks.insert(contentsOf: ts, at: at)
        }
    }

    /// In song view, whether a track has any audio in the song (a track that
    /// peaks under -60 dB, like an unplugged mic, is shown disabled).
    func hasAudio(track ti: Int) -> Bool {
        guard let si = editingSongIndex, session.tracks.indices.contains(ti),
              let p = peaks[session.tracks[ti].id], !p.contains(where: { $0 == nil }) else { return true }
        return session.peakLevel(song: si, track: ti, peaks: p) > 0.001
    }
    /// Song > Rename Song (⌘R): edits the name in the song's title, zooming
    /// to the song first if its title isn't in view.
    func renameInTimeline(_ id: String) {
        guard let t = timeline, let i = session.songIndex(id) else { return }
        let s = session.songs[i]
        if t.x(s.start) < t.visibleRect.minX || t.x(s.start) + 60 > t.visibleRect.maxX { zoomToSong(id) }
        DispatchQueue.main.async { t.beginRename(id) }
    }
    /// The song whose name is being edited in the song list (its Rename).
    @Published var listRenamingID: String?
    /// The track whose header is being dragged to a new place.
    var draggingTrackID: String?

    // MARK: - Mix (the session's in session view; the song's in song view)

    /// The song whose mix is being edited (song view), if any.
    var editingSongIndex: Int? { overrideSongs ? activeIndex : nil }

    /// A track's mix as shown: the session's, or in song view, the song's.
    func mix(track ti: Int) -> TrackMix {
        guard session.tracks.indices.contains(ti) else { return TrackMix() }
        if let si = editingSongIndex { return session.mix(song: si, track: ti) }
        return session.tracks[ti].mix
    }

    /// Changes a setting during a drag (see beginContinuousEdit). A stereo
    /// pair's other half follows, except in level.
    func setValue(track ti: Int, _ key: WritableKeyPath<TrackMix, Float>, _ value: Float) {
        let pair = settingTracks(ti, key)
        if let si = editingSongIndex {
            let id = session.songs[si].id
            update { s in for t in pair { s.setSongValue(song: id, track: t, key, value) } }
        } else {
            update { s in for t in pair { s.tracks[t].mix[keyPath: key] = value } }
        }
    }

    /// Track ti and its stereo partner, if it's linked (in track order).
    func withPartner(_ ti: Int) -> [Int] { ([ti] + (session.partner(ti).map { [$0] } ?? [])).sorted() }

    /// The tracks a setting of track ti is on: a stereo pair's level and pan
    /// are each half's own; its other settings are both halves'.
    func settingTracks(_ ti: Int, _ key: WritableKeyPath<TrackMix, Float>) -> [Int] {
        Session.linkedSetting(key) ? withPartner(ti) : [ti]
    }

    // MARK: - Stereo pairs: one level slider and a balance knob, setting each half's own level

    /// A pair's (upper u, lower l) levels as one level and a balance: as
    /// shown (in a song, the song's), or the session's.
    func pairLevel(_ u: Int, _ l: Int, sessions: Bool = false) -> (level: Float, balance: Float) {
        let mu = sessions ? session.tracks[u].mix : mix(track: u), ml = sessions ? session.tracks[l].mix : mix(track: l)
        return Session.pairLevel(left: mu.gainDB, right: ml.gainDB)
    }

    /// Sets both halves' levels (during a drag) for a level and balance.
    func setPairLevel(_ u: Int, _ l: Int, level: Float? = nil, balance: Float? = nil) {
        let now = pairLevel(u, l)
        let lv = level ?? now.level, b = balance ?? now.balance
        setValue(track: u, \.gainDB, Session.pairHalf(level: lv, balance: b, right: false))
        setValue(track: l, \.gainDB, Session.pairHalf(level: lv, balance: b, right: true))
    }

    /// Double-clicking the pair's level: in a song, both halves back to the
    /// session's levels; else the level to 0 dB, keeping the balance.
    func resetPairLevel(_ u: Int, _ l: Int) {
        if let si = editingSongIndex {
            let id = session.songs[si].id
            modify("Use Session Setting") { s in for t in [u, l] { s.resetSongValue(song: id, track: t, \.gainDB) } }
        } else {
            let b = pairLevel(u, l).balance
            modify("Reset") { s in
                s.tracks[u].mix.gainDB = Session.pairHalf(level: 0, balance: b, right: false)
                s.tracks[l].mix.gainDB = Session.pairHalf(level: 0, balance: b, right: true)
            }
        }
    }

    /// Double-clicking the balance: in a song, back to the session's balance
    /// (keeping the song's level); else centred.
    func resetPairBalance(_ u: Int, _ l: Int) {
        let b = editingSongIndex != nil ? pairLevel(u, l, sessions: true).balance : 0
        beginContinuousEdit()
        setPairLevel(u, l, balance: b)
        endContinuousEdit(editingSongIndex != nil ? "Use Session Setting" : "Reset")
    }

    /// In a song: whether it has its own levels for the pair, or its own balance.
    func overridesPairLevel(_ u: Int, _ l: Int) -> Bool { overrides(track: u, \.gainDB) || overrides(track: l, \.gainDB) }
    func overridesPairBalance(_ u: Int, _ l: Int) -> Bool {
        editingSongIndex != nil && abs(pairLevel(u, l).balance - pairLevel(u, l, sessions: true).balance) > 0.001
    }

    // MARK: - EQ

    /// Changes the EQ's bands during a drag (see beginContinuousEdit);
    /// overriding a song, that song's.
    func setEQBands(track ti: Int, _ bands: [EQBand]) {
        if let si = editingSongIndex {
            let id = session.songs[si].id
            update { s in for t in withPartner(ti) { s.setSongEQBands(song: id, track: t, bands) } }
        } else {
            update { s in for t in withPartner(ti) { s.tracks[t].mix.bands = bands } }
        }
    }

    func resetEQBands(track ti: Int) {
        beginContinuousEdit()
        setEQBands(track: ti, ParametricEQ.defaults)
        endContinuousEdit("Flatten EQ")
    }

    /// Overriding a song: whether it has its own EQ.
    func overridesEQ(track ti: Int) -> Bool {
        guard let si = editingSongIndex, let t = session.songs[si].tracks[session.tracks[ti].id] else { return false }
        return t.eqBands != nil
    }

    /// Overriding a song: back to the session's EQ in it.
    func resetSongEQ(track ti: Int) {
        guard let si = editingSongIndex else { return }
        let id = session.songs[si].id
        modify("Use Session EQ") { s in for t in withPartner(ti) { s.resetSongEQ(song: id, track: t) } }
    }

    /// The live spectrum being shown, and how many views show it (a view
    /// being replaced can stop after its successor starts).
    private var spectrum: (track: String, spectrum: Spectrum, users: Int)?

    /// A live spectrum of the track (before and after its EQ) while playing.
    /// Each call is matched by a stopSpectrum.
    func startSpectrum(track id: String) -> Spectrum? {
        if let s = spectrum, s.track == id { spectrum!.users += 1; return s.spectrum }
        if let s = spectrum { stopTaps(s.track) }
        guard let k = playerTrackIDs.firstIndex(of: id), let s = player?.graph.startSpectrum(track: k) else { return nil }
        spectrum = (id, s, 1)
        return s
    }

    func stopSpectrum(track id: String) {
        guard let s = spectrum, s.track == id else { return }
        spectrum!.users -= 1
        if spectrum!.users <= 0 { stopTaps(id); spectrum = nil }
    }

    private func stopTaps(_ id: String) {
        if let k = playerTrackIDs.firstIndex(of: id) { player?.graph.stopSpectrum(track: k) }
    }

    /// Whether the track shows as selected: it or its stereo partner is.
    func isSelected(track id: String) -> Bool {
        guard let sel = selectedTrackID else { return false }
        if sel == id { return true }
        guard let ti = session.tracks.firstIndex(where: { $0.id == sel }), let p = session.partner(ti) else { return false }
        return session.tracks[p].id == id
    }

    /// The selected track's index, if any.
    var selectedTrackIndex: Int? { session.tracks.firstIndex { $0.id == selectedTrackID } }
    /// The track the selected track's settings open below: it, or the lower
    /// half of its stereo pair.
    var editorAfterIndex: Int? { selectedTrackIndex.map { withPartner($0).max() ?? $0 } }

    /// The track a track would be linked with: the one below, or for the last, the one above.
    func linkNeighbour(_ ti: Int) -> Int? {
        ti + 1 < session.tracks.count ? ti + 1 : ti > 0 ? ti - 1 : nil
    }

    /// Links the track with its neighbour (linkNeighbour) as a stereo pair.
    func linkTrack(_ ti: Int) {
        guard let other = linkNeighbour(ti) else { return }
        guard session.tracks.indices.contains(ti), session.tracks.indices.contains(other) else { return }
        objectWillChange.send()   // for the Track menu, which watches the controller
        modify("Link Stereo Pair") { $0.link(ti, other) }
    }

    func unlinkTrack(_ ti: Int) {
        objectWillChange.send()
        modify("Unlink Stereo Pair") { $0.unlink(ti) }
    }

    /// Whether the song in song view has its own value for the setting.
    func overrides(track ti: Int, _ key: WritableKeyPath<TrackMix, Float>) -> Bool {
        guard let si = editingSongIndex else { return false }
        return session.songOverrides(song: si, track: settingTracks(ti, key)[0], key)
    }

    /// The Compression knob (during a drag): the threshold, and the make-up
    /// gain to go with it. (The details' Threshold slider sets only the threshold.)
    func setCompression(track ti: Int, _ value: Float) {
        setValue(track: ti, \.compression, value)
        setValue(track: ti, \.makeUpDB, DynamicsSettings.makeUp(for: value))
    }

    /// Double-clicking the Compression knob: its threshold and make-up gain
    /// back to the session's (in a song) or none.
    func resetCompression(track ti: Int) {
        if let si = editingSongIndex {
            let id = session.songs[si].id
            modify("Use Session Setting") { s in
                for t in withPartner(ti) {
                    s.resetSongValue(song: id, track: t, \.compression)
                    s.resetSongValue(song: id, track: t, \.makeUpDB)
                }
            }
        } else {
            modify("Reset") { s in for t in withPartner(ti) { s.tracks[t].mix.compression = 0; s.tracks[t].mix.makeUpDB = 0 } }
        }
    }

    /// Song view: back to the session's setting. Session view: to the default.
    func resetValue(track ti: Int, _ key: WritableKeyPath<TrackMix, Float>) {
        if let si = editingSongIndex {
            let id = session.songs[si].id
            let pair = settingTracks(ti, key)
            modify("Use Session Setting") { s in for t in pair { s.resetSongValue(song: id, track: t, key) } }
        } else {
            let pair = settingTracks(ti, key)
            modify("Reset") { s in for t in pair { s.tracks[t].mix[keyPath: key] = TrackMix()[keyPath: key] } }
        }
    }

    func setMute(track ti: Int, _ on: Bool) {
        if let si = editingSongIndex {
            let id = session.songs[si].id
            modify(on ? "Mute in Song" : "Unmute in Song") { s in for t in withPartner(ti) { s.setSongMute(song: id, track: t, on) } }
        } else {
            modify(on ? "Mute" : "Unmute") { s in for t in withPartner(ti) { s.tracks[t].mix.mute = on } }
        }
    }

    /// Measures every track's level in every song and sets the song's track
    /// levels (or with no song given, every song's) to bring it back to the
    /// session's usual balance (one undo step). The balance comes from every
    /// song either way.
    func suggestLevels(song only: String? = nil) {
        guard let packageURL, !suggesting, !session.songs.isEmpty else { return }
        suggesting = true
        status = "Measuring levels…"
        let urls = session.tracks.map { $0.clips.map { packageURL.appending(path: $0.file) } }
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<[[Loudness]], Error> in
                do {
                    return .success(try await withThrowingTaskGroup(of: (Int, Int, Loudness).self) { g in
                        for (i, clips) in urls.enumerated() {
                            for (j, url) in clips.enumerated() { g.addTask { (i, j, try Loudness.load(url)) } }
                        }
                        var out = urls.map { $0.map { _ in Loudness(db: []) } }
                        for try await (i, j, l) in g { out[i][j] = l }
                        return out
                    })
                } catch { return .failure(error) }
            }.value
            suggesting = false
            switch result {
            case .failure(let e):
                status = "Couldn't measure the levels: \(e.localizedDescription)"
            case .success(let envelopes):
                let levels = session.suggestedLevels(envelopes: envelopes)
                var changes = 0
                modify("Suggest Levels") { s in
                    for song in s.songs where only == nil || song.id == only {
                        for t in s.tracks {
                            let db = levels[song.id]?[t.id] ?? 0
                            if db != 0 { changes += 1 }
                            s.setSongGain(song: song.id, track: t.id, db)
                        }
                    }
                }
                status = changes == 0
                    ? (only == nil ? "Every song is already close to the session's balance."
                                   : "The song is already close to the session's balance.")
                    : "Suggested \(changes) level change\(changes == 1 ? "" : "s") (undo to go back)."
            }
        }
    }

    // MARK: - Band default mix

    /// The band's (or setup's) default mix and where it came from, if any.
    var bandMix: (BandMix, BandMix.Source)? {
        try? BandMix.load(band: session.band, setup: session.setup)
    }

    /// Who the default mix is for: the band's name (from its id) or the setup.
    var bandMixOwner: String? {
        session.band.map { Library.bandName($0) }
            ?? session.setup.map { "the \($0) setup" }
    }

    /// Gives the session the band's default mix (one undo step).
    func useBandMix() {
        guard let (mix, source) = bandMix else { status = "There's no default mix for this session's band."; return }
        var matched = 0
        modify(source.isSaved ? "Use Band Mix" : "Use REAPER Template Mix") { matched = $0.apply(mix) }
        status = "Gave \(matched) of \(session.tracks.count) tracks the "
            + (source.isSaved ? "band's default mix" : "REAPER template's levels, pans and sends") + "."
    }

    /// Saves the session's mix as its band's default, after asking.
    func saveBandMix() {
        guard let owner = bandMixOwner, let folder = BandMix.folder(band: session.band, setup: session.setup) else {
            status = "This session has no band to save a default mix for."
            return
        }
        let alert = NSAlert()
        alert.messageText = "Save this mix as the default for \(owner)?"
        alert.informativeText = "New sessions of \(owner) will start with these tracks' levels, pans, effects, "
            + "instruments and order, and this master. Sessions already made aren't changed."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let save = { [weak self] in
            guard let self else { return }
            do {
                let url = try self.session.bandMix.save(in: folder)
                self.status = "Saved as the default mix for \(owner) (\(url.lastPathComponent))."
                self.objectWillChange.send()
            } catch {
                self.status = "Couldn't save the band's mix: \(error.localizedDescription)"
            }
        }
        if let window {
            alert.beginSheetModal(for: window) { r in if r == .alertFirstButtonReturn { MainActor.assumeIsolated { save() } } }
        } else if alert.runModal() == .alertFirstButtonReturn {
            save()
        }
    }

    /// Compares the song with every song the band's library knows
    /// (except this session's own), for the panel to offer as names.
    func identifySong(_ id: String) {
        guard let packageURL, identifying == nil, let i = session.songIndex(id) else { return }
        let req: IdentifyRequest?
        do { req = try session.identifyRequest(song: i, package: packageURL) } catch {
            status = "Couldn't read the audio: \(error.localizedDescription)"; return
        }
        guard let req else { status = "Pick the session's band to compare with its songs."; return }
        identifying = id
        identified = nil
        Task {
            defer { identifying = nil }
            do {
                let r = try await Analyzer.background { try Analyzer.identify(req) }
                if r.matches.isEmpty { status = "The band's library has no songs to compare with yet." }
                else { identified = (id, r) }
            } catch {
                status = "Couldn't identify the song: \(error.localizedDescription)"
            }
        }
    }

    /// Identifies every song that's untitled or has a guessed name (songs
    /// you've named are left alone), as import does: a confident match names
    /// the song, a likely one names it as a guess to confirm. One undo step.
    func identifyAllSongs() {
        guard let packageURL, identifying == nil else { return }
        let targets = session.songs.indices.filter {
            session.songs[$0].nameGuessed || Session.isUntitled(session.songs[$0].name)
        }
        guard !targets.isEmpty else { status = "Every song has a name you've given it."; return }
        let requests: [(String, IdentifyRequest)]
        do {
            requests = try targets.compactMap { i in
                try session.identifyRequest(song: i, package: packageURL).map { (session.songs[i].id, $0) }
            }
        } catch {
            status = "Couldn't read the audio: \(error.localizedDescription)"; return
        }
        guard !requests.isEmpty else { status = "Pick the session's band to compare with its songs."; return }
        identifying = "all"
        status = "Identifying \(requests.count) songs…"
        Task {
            defer { identifying = nil }
            // Four at a time.
            var results: [(String, IdentifyResult)] = []
            await withTaskGroup(of: (String, IdentifyResult?).self) { group in
                var next = 0
                func add() {
                    guard next < requests.count else { return }
                    let (id, req) = requests[next]; next += 1
                    group.addTask { (id, try? await Analyzer.background { try Analyzer.identify(req) }) }
                }
                for _ in 0..<4 { add() }
                while let (id, r) = await group.next() {
                    if let r { results.append((id, r)) }
                    status = "Identifying songs (\(results.count) of \(requests.count))…"
                    add()
                }
            }
            var named = 0, guessed = 0
            modify("Identify All Songs") { s in
                for (id, r) in results {
                    guard let i = s.songIndex(id), let name = r.guess, r.level != "none",
                          s.songs[i].nameGuessed || Session.isUntitled(s.songs[i].name) else { continue }
                    s.songs[i].name = name
                    s.songs[i].nameGuessed = r.level != "confident"
                    if r.level == "confident" { named += 1 } else { guessed += 1 }
                }
            }
            let none = results.count - named - guessed
            status = "Identified \(named) song\(named == 1 ? "" : "s")"
                + (guessed > 0 ? ", \(guessed) more as guesses to confirm" : "")
                + (none > 0 ? "; \(none) not recognised" : "") + "."
        }
    }

    /// The song's number: its place in the session, shared or not (so it
    /// keeps its number if it's shared later).
    func songNumber(_ id: String) -> Int? { session.songIndex(id).map { $0 + 1 } }

    /// For testing: launch with `-testSnapshot <file.png>` to have the window
    /// draw itself into a PNG a few seconds after it opens (works even while
    /// the screen is locked, unlike screencapture).
    private func snapshotForTesting() {
        guard let path = UserDefaults.standard.string(forKey: "testSnapshot") else { return }
        if UserDefaults.standard.bool(forKey: "testPublish") { showPublish = true }   // -testPublish YES
        if UserDefaults.standard.bool(forKey: "testSessionSettings") { showSessionSettings = true }   // -testSessionSettings YES
        // -testBalance YES (with -testTrack, a stereo pair's half): plays, turns its balance
        // left, centre and right, and writes each half's meter level to .balance.txt.
        if UserDefaults.standard.bool(forKey: "testBalance") {
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                guard let ti = selectedTrackIndex else { return }
                let halves = withPartner(ti)
                togglePlay()
                var log: [String] = []
                for b in [Float(0), -1, 0, 1, 0.5] {
                    beginContinuousEdit(); setPairLevel(halves[0], halves[1], balance: b); endContinuousEdit("Balance")
                    try? await Task.sleep(for: .seconds(1.5))
                    log.append(String(format: "balance %+.1f: ", b)
                               + halves.map { String(format: "%.4f", meterLevel($0)) }.joined(separator: ", "))
                }
                togglePlay()
                try? log.joined(separator: "\n").write(to: URL(filePath: path + ".balance.txt"), atomically: true, encoding: .utf8)
            }
        }
        if UserDefaults.standard.bool(forKey: "testEQDetails") {   // -testEQDetails YES: the selected track's EQ details
            Task { try? await Task.sleep(for: .seconds(1.5)); advancedEQOpen = true }
        }
        // -testDynamicsDetails YES: the selected track's (-testTrack) dynamics details;
        // then, as if its knob were turned to 60% and the Threshold slider to -32 dB, note the make-up gain and whether they stayed open; -testPlay YES plays.
        if UserDefaults.standard.bool(forKey: "testDynamicsDetails") {
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                dynamicsDetailsOpen = true
                if UserDefaults.standard.bool(forKey: "testPlay") { togglePlay() }
                try? await Task.sleep(for: .seconds(0.8))
                var log: [String] = []
                if let ti = selectedTrackIndex {
                    beginContinuousEdit()
                    for v in stride(from: Float(0.1), through: 0.6, by: 0.1) {
                        setCompression(track: ti, v)   // as the knob does
                        try? await Task.sleep(for: .seconds(0.1))
                    }
                    endContinuousEdit("Change Compression")
                    let m = mix(track: ti)
                    log.append(String(format: "knob to 60%%: compression %.2f, make-up %.2f dB", m.compression, m.makeUpDB))
                    // The details' Threshold slider to -32 dB: the make-up gain stays.
                    beginContinuousEdit()
                    setValue(track: ti, \.compression, DynamicsSettings.compression(for: -32))
                    endContinuousEdit("Change Threshold")
                    let n = mix(track: ti)
                    log.append(String(format: "threshold slider to -32 dB: compression %.2f, make-up %.2f dB", n.compression, n.makeUpDB))
                }
                try? await Task.sleep(for: .seconds(0.5))
                log.append("details open after turning the knob: \(dynamicsDetailsOpen)")
                try? log.joined(separator: "\n").write(to: URL(filePath: path + ".dynamics.txt"), atomically: true, encoding: .utf8)
            }
        }
        // -testKeys YES: → twice, Tab, →, ← twice, Tab, ⇧Tab, and note the playhead and song after each.
        if UserDefaults.standard.bool(forKey: "testKeys") {
            Task {
                try? await Task.sleep(for: .seconds(2.5))
                @MainActor func key(_ code: UInt16, _ down: Bool, _ flags: NSEvent.ModifierFlags = []) {
                    guard let w = window, let e = NSEvent.keyEvent(
                        with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: flags, timestamp: 0,
                        windowNumber: w.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                        isARepeat: false, keyCode: code) else { return }
                    NSApp.postEvent(e, atStart: false)
                }
                @MainActor func state() -> String {
                    guard let tl = timeline else { return "-" }
                    return String(format: "playhead %.1f, x %.0f, song %@", position, tl.visibleRect.minX,
                                  activeSongID.flatMap { songNumber($0) }.map(String.init) ?? "none")
                }
                var log = ["start: " + state()]
                for (name, code, flags) in [("→", 124, []), ("→", 124, []), ("Tab", 48, []), ("→", 124, []), ("←", 123, []),
                                            ("←", 123, []), ("Tab", 48, []), ("⇧Tab", 48, .shift)] as [(String, UInt16, NSEvent.ModifierFlags)] {
                    key(code, true, flags); key(code, false, flags)
                    try? await Task.sleep(for: .seconds(0.2)); log.append("after \(name): " + state())
                }
                try? log.joined(separator: "\n").write(to: URL(filePath: path + ".keys.txt"), atomically: true, encoding: .utf8)
            }
        }
        // -testStopAtEnd YES: play the active song's last 1.5 s, and note where it stopped.
        if UserDefaults.standard.bool(forKey: "testStopAtEnd") {
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                guard let s = activeSong else { return }
                seek(to: s.end - 1.5)
                togglePlay()
                try? await Task.sleep(for: .seconds(3))
                let line = String(format: "end %.2f, playing %@, position %.2f\n", s.end, isPlaying ? "yes" : "no", position)
                try? line.write(to: URL(filePath: path + ".stop.txt"), atomically: true, encoding: .utf8)
            }
        }
        // -testSelection YES: the active song's fade-out test (its last 5 s,
        // selected, then played), then the same looped; note where each was.
        if UserDefaults.standard.bool(forKey: "testSelection") {
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                guard let s = activeSong else { return }
                testFade(s.id, out: true)
                try? await Task.sleep(for: .seconds(0.5))
                var log = [String(format: "song %.2f–%.2f, selection %.2f–%.2f", s.start, s.end,
                                  timeSelection?.lowerBound ?? -1, timeSelection?.upperBound ?? -1)]
                log.append(String(format: "after 0.5 s: playing %@ at %.2f", isPlaying ? "yes" : "no", position))
                try? await Task.sleep(for: .seconds(5.5))
                log.append(String(format: "after 6 s: playing %@ at %.2f", isPlaying ? "yes" : "no", position))
                loop = true
                togglePlay()
                try? await Task.sleep(for: .seconds(7))
                log.append(String(format: "looping, after 7 s: playing %@ at %.2f", isPlaying ? "yes" : "no", position))
                togglePlay()
                try? (log.joined(separator: "\n") + "\n").write(to: URL(filePath: path + ".sel.txt"), atomically: true, encoding: .utf8)
            }
        }
        // -testAdd YES: Add with a selection inside the selected song (refused),
        // then one over its end (adds the rest); note what happened.
        if UserDefaults.standard.bool(forKey: "testAdd") {
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                guard let s = activeSong else { return }
                var log: [String] = []
                timeSelection = (s.start + 10)..<(s.end - 10)
                log.append("inside: addable \(addableSpan.map { "\($0)" } ?? "none")")
                let gapEnd = session.songs.first { $0.start >= s.end }?.start ?? duration
                timeSelection = (s.end - 20)..<(s.end + 30)
                log.append(String(format: "over the end (%.2f, next song at %.2f): addable %@", s.end, gapEnd,
                                  addableSpan.map { "\($0)" } ?? "none"))
                addSongFromSelection()
                if let n = activeSong { log.append(String(format: "added %@ %.2f–%.2f", n.name, n.start, n.end)) }
                timeSelection = (s.start + 10)..<(s.end - 10)
                addSongFromSelection()   // refused: pops up a message
                log.append("status: \(status)")
                try? (log.joined(separator: "\n") + "\n").write(to: URL(filePath: path + ".add.txt"), atomically: true, encoding: .utf8)
                try? await Task.sleep(for: .seconds(6))
                try? "status after 6 s: '\(status)'\n".write(to: URL(filePath: path + ".add2.txt"), atomically: true, encoding: .utf8)
            }
        }
        // -testIdentifyAll YES: Identify All Songs, and note the result and names.
        if UserDefaults.standard.bool(forKey: "testIdentifyAll") {
            Task {
                try? await Task.sleep(for: .seconds(1))
                let before = session.songs.map { $0.name + ($0.nameGuessed ? " ?" : "") }
                let t0 = Date()
                identifyAllSongs()
                try? await Task.sleep(for: .milliseconds(200))
                while identifying != nil { try? await Task.sleep(for: .milliseconds(100)) }
                let after = session.songs.map { $0.name + ($0.nameGuessed ? " ?" : "") }
                let lines = zip(before, after).map { $0 == $1 ? $0 : "\($0) → \($1)" }
                try? ([String(format: "%.1f s: %@", Date().timeIntervalSince(t0), status)] + lines).joined(separator: "\n")
                    .write(to: URL(filePath: path + ".identifyall.txt"), atomically: true, encoding: .utf8)
            }
        }
        // -testIdentify YES: identify the selected song, and note what it heard.
        if UserDefaults.standard.bool(forKey: "testIdentify") {
            Task {
                try? await Task.sleep(for: .seconds(2))
                if let id = activeSongID { identifySong(id) }
                while identifying != nil { try? await Task.sleep(for: .milliseconds(100)) }
                let r = identified.map { "\($0.result.level): " + $0.result.matches.map(\.name).joined(separator: ", ") }
                try? "\(r ?? "nothing") / \(status)\n".write(to: URL(filePath: path + ".identify.txt"), atomically: true, encoding: .utf8)
            }
        }
        Task {
            let delay = UserDefaults.standard.double(forKey: "testSnapshotDelay")
            try? await Task.sleep(for: .seconds(delay > 0 ? delay : 4))
            let shown = window?.attachedSheet ?? window
            guard let view = shown?.contentView?.superview ?? shown?.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            // Layer-backed content (like the sidebar) only shows up when the layers draw.
            if let layer = view.layer, let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                layer.render(in: ctx.cgContext)
            }
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(filePath: path))
            // Pop-ups showing (their own windows): beside it, as <file>.popup<n>.png.
            for (n, w) in NSApp.windows.filter({ $0.isVisible && $0 !== window && "\(type(of: $0))".contains("Popover") }).enumerated() {
                guard let v = w.contentView?.superview ?? w.contentView,
                      let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                v.cacheDisplay(in: v.bounds, to: r)
                try? r.representation(using: .png, properties: [:])?.write(to: URL(filePath: path + ".popup\(n).png"))
                if let window {   // where it is, from the window's top left (y down)
                    let f = w.frame, wf = window.frame
                    try? String(format: "x %.0f…%.0f, y %.0f…%.0f in a %.0f×%.0f window", f.minX - wf.minX, f.maxX - wf.minX,
                                wf.maxY - f.maxY, wf.maxY - f.minY, wf.width, wf.height)
                        .write(to: URL(filePath: path + ".popup\(n).txt"), atomically: true, encoding: .utf8)
                }
            }
            let edited = window?.isDocumentEdited ?? false
            // -testSaveTwice YES: three edits, each autosaved, then a plain save;
            // note any sheet (e.g. "changed by another application").
            if UserDefaults.standard.bool(forKey: "testSaveTwice"), let window,
               let doc = NSDocumentController.shared.document(for: window) {
                var log: [String] = []
                for k in 1...3 {
                    modify("Test Edit \(k)") { $0.notes = "test edit \(k)" }
                    try? await Task.sleep(for: .milliseconds(400))
                    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                        doc.autosave(withImplicitCancellability: false) { e in
                            log.append("autosave \(k): \(e.map { "\($0)" } ?? "ok")"); done.resume()
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(1200))
                }
                modify("Test Edit 4") { $0.notes = "test edit 4" }
                try? await Task.sleep(for: .milliseconds(400))
                doc.save(nil)
                try? await Task.sleep(for: .seconds(1.5))
                log.append("sheet: \(window.attachedSheet != nil), edited \(doc.isDocumentEdited), json-only saves \(DocumentSettings.savesInPlace.value)")
                try? (log.joined(separator: "\n") + "\n").write(to: URL(filePath: path + ".save2.txt"), atomically: true, encoding: .utf8)
            }
            // -testClose YES: make an edit, try to close, and note whether it asks.
            if UserDefaults.standard.bool(forKey: "testClose"), let window {
                modify("Test Edit") { $0.notes = "test edit" }
                try? await Task.sleep(for: .milliseconds(300))
                let level = undoManager?.groupingLevel ?? -1
                if let e = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                              windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
                    NSApp.postEvent(e, atStart: false)
                }
                try? await Task.sleep(for: .milliseconds(300))
                let doc = NSDocumentController.shared.document(for: window)
                try? "grouping level before the event \(level), doc \(doc != nil), same undo manager \(doc?.undoManager === undoManager), doc edited \(doc?.isDocumentEdited ?? false), window edited \(window.isDocumentEdited), doc undo \(doc?.undoManager?.undoActionName ?? "-")\n"
                    .write(to: URL(filePath: path + ".undo.txt"), atomically: true, encoding: .utf8)
                window.performClose(nil)
                try? await Task.sleep(for: .seconds(1))
                try? "asked to save: \(window.attachedSheet != nil), autosaves in place: \(NSDocumentController.shared.documents.map { type(of: $0).autosavesInPlace }), json-only saves: \(DocumentSettings.savesInPlace.value)\n"
                    .write(to: URL(filePath: path + ".close.txt"), atomically: true, encoding: .utf8)
            }
            try? "edited \(edited), undo: \(undoManager?.undoActionName ?? "-")\n"
                .write(to: URL(filePath: path + ".txt"), atomically: true, encoding: .utf8)
        }
    }

    // MARK: - Keys

    /// Space plays and pauses, and Delete deletes the selected song, unless
    /// you're typing in a text field.
    private func installKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            let code = event.keyCode, flags = event.modifierFlags, eventWindow = event.window
            let down = event.type == .keyDown, isRepeat = down && event.isARepeat
            let handled = MainActor.assumeIsolated {
                self?.handleKey(code, flags, eventWindow, down: down, isRepeat: isRepeat) ?? false
            }
            return handled ? nil : event
        }
        // Clicking anywhere that isn't a text field ends editing in one (a
        // name being edited is saved): SwiftUI keeps the focus otherwise.
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let window = self?.window, event.window === window, window.firstResponder is NSText,
                      let hit = window.contentView?.hitTest(event.locationInWindow) else { return }
                if !(hit is NSText || hit is NSTextField || hit.superview is NSTextField) {
                    window.makeFirstResponder(nil)
                }
            }
            return event
        }
    }

    private func handleKey(_ code: UInt16, _ flags: NSEvent.ModifierFlags, _ eventWindow: NSWindow?,
                           down: Bool, isRepeat: Bool) -> Bool {
        guard down, let window, eventWindow === window, !(window.firstResponder is NSText),
              flags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch code {
        case 49: togglePlay()                                   // space
        case 51, 117: deleteSelected()                          // delete, forward delete
        case 48: selectNeighbour(flags.contains(.shift) ? -1 : 1)   // tab, shift-tab
        case 123, 124: nudgePlayhead(code == 123 ? -1 : 1)     // ← →
        case 24, 69: timeline?.zoom(by: 1.5)                    // = or + (and the keypad's +)
        case 27, 78: timeline?.zoom(by: 1 / 1.5)                // - (and the keypad's)
        case 36: playFromStart()                                // return
        case 53 where advancedEQOpen: advancedEQOpen = false     // escape: a pop-up,
        case 53 where dynamicsDetailsOpen: dynamicsDetailsOpen = false
        case 53 where timeline?.closePopover() == true: break
        case 53 where timeSelection != nil: timeSelection = nil   // else the timeline selection
        default: return false
        }
        return true
    }
}

func clock(_ s: Double) -> String {
    let t = Int(max(0, s))
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
                     : String(format: "%d:%02d", t / 60, t % 60)
}
