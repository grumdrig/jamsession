import JamSessionCore
import SwiftUI

@main
struct JamSessionApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("Welcome to Jam Session", id: "welcome") {
            WelcomeView()
        }
        .defaultLaunchBehavior(.presented)
        .restorationBehavior(.disabled)
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .commandsRemoved()   // not in the Window menu: it comes and goes by itself

        DocumentGroup(newDocument: { SessionDocument() }) { file in
            DocumentWindow(document: file.document, url: file.fileURL)
        }
        .defaultSize(width: 1400, height: 860)
        .commands { SessionCommands(); SidebarCommands() }

        Window("Import Recording", id: "import") {
            ImportView(model: .shared)
                .onAppear {   // for testing: launch with -testImport <R16 folder>
                    if let p = UserDefaults.standard.string(forKey: "testImport"), ImportModel.shared.folders.isEmpty {
                        ImportModel.shared.begin([URL(filePath: p)])
                    }
                }
        }
        .defaultLaunchBehavior(UserDefaults.standard.string(forKey: "testImport") != nil ? .presented : .suppressed)
        .restorationBehavior(.disabled)   // it only makes sense after choosing a recording
        .windowResizability(.contentSize)
        .commandsRemoved()   // not in the Window menu: File > Import Recording… opens it
    }
}

struct SessionCommands: Commands {
    @FocusedObject var controller: SessionController?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Import Recording…") {
                ImportModel.shared.chooseAndBegin { openWindow(id: "import"); dismissWindow(id: "welcome") }
            }
            .keyboardShortcut("i")
            Divider()
            Button("Use Band Default Mix") { controller?.useBandMix() }
                .disabled(controller.map { $0.session.band == nil && $0.session.setup == nil } ?? true)
            Button("Save Mix as Band Default…") { controller?.saveBandMix() }
                .disabled(controller.map { $0.session.band == nil && $0.session.setup == nil } ?? true)
            Divider()
            Button("Album Info…") { controller?.showAlbumInfo = true }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(controller == nil)
            Button("Publish…") { controller?.showPublish = true }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(controller == nil)
        }
        CommandMenu("Song") {
            let c = controller, songs = c?.session.songs ?? [], si = c?.selectedIndex
            Button("Split at Playhead") { c?.splitAtPlayhead() }
                .keyboardShortcut("t")
                .disabled(songs.isEmpty)
            Button("Merge with Next") { c?.mergeSelected() }
                .keyboardShortcut("j")
                .disabled(si.map { $0 + 1 >= songs.count } ?? true)
            Button("Add Song from Selection") { controller?.addSongFromSelection() }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(controller?.addableSpan == nil)
            Button("Delete Song") { controller?.deleteSelected() }
                .disabled(controller?.selectedSongID == nil)
            Divider()
            Button("Rename Song") {
                guard let c = controller, let id = c.selectedSongID else { return }
                c.renamingSongID = id
            }
            .keyboardShortcut("r")
            .disabled(controller?.selectedSongID == nil || controller?.selectedTrackID != nil)
            Button("Confirm Name") { controller?.selectedSongID.map { controller?.confirmName($0) } }
                .keyboardShortcut("k")
                .disabled(!(si.map { songs[$0].nameGuessed } ?? false))
            Button("Identify Song") { controller?.selectedSongID.map { controller?.identifySong($0) } }
                .disabled(controller?.selectedSongID == nil || controller?.identifying != nil)
            Button("Identify All Songs") { controller?.identifyAllSongs() }
                .disabled(c == nil || c?.identifying != nil || c?.session.band == nil || songs.isEmpty)
            Button(controller?.selectedSongID == nil ? "Suggest Levels for Every Song" : "Suggest Levels for This Song") {
                controller?.suggestLevels(song: controller?.selectedSongID)
            }
                .disabled(c == nil || c?.suggesting == true || songs.isEmpty)
            Button("Reset All Track Edits") { controller?.selectedSongID.map { controller?.resetTrackEdits($0) } }
                .disabled(controller?.selectedSong?.tracks.isEmpty ?? true)
            Divider()
            Button("Toggle Album Export") {
                if let c = controller, let i = c.selectedIndex { c.setShare(c.session.songs[i].id, !c.session.songs[i].share) }
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(si == nil)
            Button("Toggle Fingerprinting") {
                if let c = controller, let i = c.selectedIndex {
                    c.setFingerprint(c.session.songs[i].id, !c.session.songs[i].fingerprint)
                }
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(si == nil)
            Divider()
            Button("Previous Song (⇧Tab)") { c?.selectNeighbour(-1) }
                .disabled(songs.isEmpty)
            Button("Next Song (Tab)") { c?.selectNeighbour(1) }
                .disabled(songs.isEmpty)
        }
        CommandMenu("Track") {
            let c = controller, ti = c?.selectedTrackIndex
            let linked = ti.flatMap { c?.session.partner($0) } != nil
            Button("Link as Stereo Pair") { ti.map { c?.linkTrack($0) } }
                .disabled(ti == nil || (c?.session.tracks.count ?? 0) < 2 || linked)
            Button("Unlink Stereo Pair") { ti.map { c?.unlinkTrack($0) } }
                .disabled(!linked)
        }
        CommandMenu("Transport") {
            Button("Play / Pause (Space)") { controller?.togglePlay() }
                .disabled(controller == nil)
            Button(controller?.loop == true ? "Loop Off" : "Loop On") { controller?.loop.toggle() }
                .keyboardShortcut("l")
                .disabled(controller == nil)
            Button("Play Selected Song (Return)") { controller?.selectedSongID.map { controller?.playSong($0) } }
                .disabled(controller?.selectedSongID == nil)
            Button("Go to Start") { controller?.goToStart() }
                .keyboardShortcut(.home, modifiers: [])
                .disabled(controller == nil)
        }
        CommandGroup(after: .toolbar) {
            Button("Session Editor") { controller?.showSessionEditor() }
                .keyboardShortcut("1")
                .disabled(controller == nil)
                .help("Deselect everything, so the editing area shows the session's album, loudness and band mix")
            Button("Deselect Song (Esc)") { controller?.deselect() }
                .disabled(controller?.selectedSongID == nil)
            Button("Zoom to Song") { controller?.zoomToSong() }
                .keyboardShortcut("2")
                .disabled(controller?.selectedSongID == nil)
            Divider()
            Button("Zoom In") { controller?.timeline?.zoom(by: 1.5) }
                .keyboardShortcut("=")
                .disabled(controller == nil)
            Button("Zoom Out") { controller?.timeline?.zoom(by: 1 / 1.5) }
                .keyboardShortcut("-")
                .disabled(controller == nil)
            Button("Zoom to Fit") { controller?.timeline?.zoomToFit() }
                .keyboardShortcut("0")
                .disabled(controller == nil)
            Divider()
        }
    }
}
