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
    @Published private(set) var status = ""
    @Published var selectedSongID: String?
    @Published var showMixer = false
    @Published var follow = true            // keep the playhead in view while playing

    /// Waveforms, per track, per clip (nil until loaded).
    private(set) var peaks: [[Peaks?]] = []
    private(set) var duration: Double = 0
    weak var timeline: TimelineNSView?
    weak var window: NSWindow? { didSet { installKeyMonitor() } }

    private var cancellables: Set<AnyCancellable> = []
    private var keyMonitor: Any?
    private var continuousStart: Session?

    init(document: SessionDocument, packageURL: URL?) {
        self.document = document
        self.packageURL = packageURL
        document.$session
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.sessionChanged() }
            .store(in: &cancellables)
        load()
    }

    isolated deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    var session: Session { document.session }

    private func load() {
        guard let packageURL else {
            status = "This session hasn't been saved yet."
            return
        }
        do {
            let rec = try SessionPackage.recording(session, in: packageURL)
            duration = rec.duration
            let p = try Player(recording: rec)
            p.graph.apply(session.tracks.map(\.mix), master: session.master)
            player = p
        } catch {
            status = "Can't play this session: \(error.localizedDescription)"
        }
        loadPeaks()
    }

    private func loadPeaks() {
        guard let packageURL else { return }
        peaks = session.tracks.map { Array(repeating: nil, count: $0.clips.count) }
        for (i, t) in session.tracks.enumerated() {
            for (j, c) in t.clips.enumerated() {
                let url = packageURL.appending(path: c.file)
                Task.detached(priority: .userInitiated) {
                    let p = try? Peaks.load(url)
                    await MainActor.run { [weak self] in
                        guard let self, i < self.peaks.count, j < self.peaks[i].count else { return }
                        self.peaks[i][j] = p
                        self.timeline?.needsDisplay = true
                    }
                }
            }
        }
    }

    /// The session changed (an edit, undo or redo): bring playback and the view up to date.
    private func sessionChanged() {
        player?.graph.apply(session.tracks.map(\.mix), master: session.master)
        if let id = selectedSongID, session.songIndex(id) == nil { selectedSongID = nil }
        timeline?.needsDisplay = true
        timeline?.labels?.needsDisplay = true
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

    /// For changes made continuously (dragging a slider or an edge): call
    /// begin when it starts and end when it's done, to make one undo step.
    func beginContinuousEdit() {
        if continuousStart == nil { continuousStart = document.session }
    }

    func endContinuousEdit(_ actionName: String) {
        guard let old = continuousStart else { return }
        continuousStart = nil
        if old != document.session { registerUndo(restoring: old, actionName) }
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
        if player.isPlaying { player.pause() } else { player.play() }
        objectWillChange.send()
    }

    func seek(to t: Double) {
        player?.seek(to: max(0, min(duration, t)))
        timeline?.needsDisplay = true
    }

    func goToStart() { seek(to: 0) }

    func playSong(_ id: String) {
        guard let i = session.songIndex(id) else { return }
        seek(to: session.songs[i].start)
        if !isPlaying { togglePlay() }
    }

    // MARK: - Songs

    var selectedIndex: Int? { selectedSongID.flatMap { session.songIndex($0) } }

    /// Selects a song; from the list, also moves the playhead to it and shows it.
    func select(_ id: String?, seek: Bool = false) {
        selectedSongID = id
        guard let id, let i = session.songIndex(id) else { return }
        if seek {
            let s = session.songs[i]
            self.seek(to: s.start)
            timeline?.reveal(s.start, s.end)
        }
        timeline?.needsDisplay = true
    }

    func selectNeighbour(_ step: Int) {
        guard !session.songs.isEmpty else { return }
        let i = selectedIndex.map { $0 + step } ?? (step > 0 ? 0 : session.songs.count - 1)
        guard session.songs.indices.contains(i) else { return }
        select(session.songs[i].id, seek: true)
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
        guard let id = selectedSongID else { return }
        modify("Merge Songs") { $0.mergeWithNext(id) }
    }

    func deleteSelected() {
        guard let id = selectedSongID else { return }
        let next = selectedIndex.flatMap { $0 + 1 < session.songs.count ? session.songs[$0 + 1].id : nil }
        modify("Delete Song") { $0.deleteSong(id) }
        selectedSongID = next
    }

    /// A new song from the playhead to the next song (or 4 minutes on).
    func addSongAtPlayhead() {
        let t = position
        var id: String?
        modify("Add Song") { id = $0.addSong(start: t, end: t + 240, duration: duration) }
        if let id { select(id) } else { status = "There's already a song at the playhead." }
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

    /// The song's number in the export (songs not shared aren't numbered).
    func exportNumber(_ id: String) -> Int? {
        var n = 0
        for s in session.songs where s.share {
            n += 1
            if s.id == id { return n }
        }
        return nil
    }

    // MARK: - Keys

    /// Space plays and pauses, and Delete deletes the selected song, unless
    /// you're typing in a text field.
    private func installKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let code = event.keyCode, flags = event.modifierFlags, eventWindow = event.window
            let handled = MainActor.assumeIsolated { self?.handleKey(code, flags, eventWindow) ?? false }
            return handled ? nil : event
        }
    }

    private func handleKey(_ code: UInt16, _ flags: NSEvent.ModifierFlags, _ eventWindow: NSWindow?) -> Bool {
        guard let window, eventWindow === window, !(window.firstResponder is NSText),
              flags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch code {
        case 49: togglePlay()                                   // space
        case 51, 117: deleteSelected()                          // delete, forward delete
        case 123: selectNeighbour(-1)                           // left arrow
        case 124: selectNeighbour(1)                            // right arrow
        case 36: if let id = selectedSongID { playSong(id) }    // return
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
