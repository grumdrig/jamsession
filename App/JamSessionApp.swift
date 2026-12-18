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
                .disabled(controller?.session.band == nil && controller?.session.setup == nil)
            Button("Save Mix as Band Default…") { controller?.saveBandMix() }
                .disabled(controller?.session.band == nil && controller?.session.setup == nil)
            Divider()
            Button("Album Info…") { controller?.showAlbumInfo = true }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(controller == nil)
            Button("Publish…") { controller?.showPublish = true }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(controller == nil)
        }
        CommandMenu("Song") {
            Button("Split at Playhead") { controller?.splitAtPlayhead() }
                .keyboardShortcut("t")
            Button("Merge with Next") { controller?.mergeSelected() }
                .keyboardShortcut("j")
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
            Button("Identify Song") { controller?.selectedSongID.map { controller?.identifySong($0) } }
                .disabled(controller?.selectedSongID == nil || controller?.identifying != nil)
            Button("Identify All Songs") { controller?.identifyAllSongs() }
                .disabled(controller == nil || controller?.identifying != nil || controller?.session.band == nil)
            Button(controller?.selectedSongID == nil ? "Suggest Levels for Every Song" : "Suggest Levels for This Song") {
                controller?.suggestLevels(song: controller?.selectedSongID)
            }
                .disabled(controller == nil || controller?.suggesting == true)
            Button("Reset All Track Edits") { controller?.selectedSongID.map { controller?.resetTrackEdits($0) } }
                .disabled(controller?.selectedSong?.tracks.isEmpty ?? true)
            Divider()
            Button("Toggle Album Export") {
                if let c = controller, let i = c.selectedIndex { c.setShare(c.session.songs[i].id, !c.session.songs[i].share) }
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            Button("Toggle Fingerprinting") {
                if let c = controller, let i = c.selectedIndex {
                    c.setFingerprint(c.session.songs[i].id, !c.session.songs[i].fingerprint)
                }
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            Divider()
            Button("Previous Song (⇧Tab)") { controller?.selectNeighbour(-1) }
            Button("Next Song (Tab)") { controller?.selectNeighbour(1) }
        }
        CommandMenu("Track") {
            let c = controller, ti = c?.selectedTrackIndex
            let linked = ti.flatMap { c?.session.partner($0) } != nil
            Button("Link with Track Above as Stereo Pair") { ti.map { c?.linkTrack($0, -1) } }
                .disabled(ti == nil || ti == 0 || linked)
            Button("Link with Track Below as Stereo Pair") { ti.map { c?.linkTrack($0, 1) } }
                .disabled(ti == nil || ti! + 1 >= (c?.session.tracks.count ?? 0) || linked)
            Button("Unlink Stereo Pair") { ti.map { c?.unlinkTrack($0) } }
                .disabled(!linked)
        }
        CommandMenu("Transport") {
            Button("Play / Pause (Space)") { controller?.togglePlay() }
            Button(controller?.loop == true ? "Loop Off" : "Loop On") { controller?.loop.toggle() }
                .keyboardShortcut("l")
            Button("Play Selected Song (Return)") { controller?.selectedSongID.map { controller?.playSong($0) } }
            Button("Go to Start") { controller?.goToStart() }
                .keyboardShortcut(.home, modifiers: [])
        }
        CommandGroup(after: .toolbar) {
            Button("Deselect Song (Esc)") { controller?.deselect() }
                .disabled(controller?.selectedSongID == nil)
            Button("Zoom to Song") { controller?.zoomToSong() }
                .keyboardShortcut("2")
                .disabled(controller?.selectedSongID == nil)
            Divider()
            Button("Zoom In") { controller?.timeline?.zoom(by: 1.5) }
                .keyboardShortcut("=")
            Button("Zoom Out") { controller?.timeline?.zoom(by: 1 / 1.5) }
                .keyboardShortcut("-")
            Button("Zoom to Fit") { controller?.timeline?.zoomToFit() }
                .keyboardShortcut("0")
            Button("Welcome to Jam Session") { openWindow(id: "welcome") }
                .keyboardShortcut("1", modifiers: [.command, .shift])
            Divider()
        }
    }
}
