import JamSessionCore
import SwiftUI

/// A session's window: songs on the left; the transport, timeline and mixer on the right.
struct DocumentWindow: View {
    @ObservedObject var document: SessionDocument
    @StateObject private var controller: SessionController
    /// The song list starts hidden (the sidebar button or View > Show Sidebar, ⌃⌘S).
    @State private var columns = NavigationSplitViewVisibility.detailOnly
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    private let url: URL?

    init(document: SessionDocument, url: URL?) {
        self.document = document
        self.url = url
        _controller = StateObject(wrappedValue: SessionController(document: document, packageURL: url))
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SongList(controller: controller, document: document)
                .navigationSplitViewColumnWidth(min: 240, ideal: 300, max: 420)
        } detail: {
            VStack(spacing: 0) {
                TransportBar(controller: controller)
                Divider()
                HStack(spacing: 0) {
                    TrackHeaders(controller: controller, document: document)
                    TimelineRepresentable(controller: controller)
                }
                .frame(minHeight: 200)
                Divider()
                // The master below the track headers, and the editing area beside it.
                HStack(spacing: 0) {
                    MasterHeader(controller: controller, document: document)
                        .frame(width: TrackHeaders.width)
                        .background(Color(nsColor: .windowBackgroundColor))
                        .overlay(alignment: .trailing) { Divider() }
                    EditingArea(controller: controller, document: document)
                }
                .frame(height: 250)
            }
        }
        .frame(minWidth: 900, minHeight: 560)
        .sheet(isPresented: $controller.showPublish) {
            PublishSheet(controller: controller, document: document)
        }
        .sheet(isPresented: $controller.showAlbumInfo) {
            AlbumInfoSheet(controller: controller, document: document)
        }
        .focusedSceneObject(controller)
        .onAppear {
            controller.undoManager = undoManager
            AppState.shared.didOpen(url)
            dismissWindow(id: "welcome")
        }
        .onDisappear {
            AppState.shared.didClose(url)
            Task {   // the last session closed: back to the welcome window
                try? await Task.sleep(for: .milliseconds(300))
                if NSDocumentController.shared.documents.isEmpty && !ImportModel.shared.isOpen
                    && !AppState.shared.terminating {
                    openWindow(id: "welcome")
                }
            }
        }
        .onChange(of: undoManager) { controller.undoManager = undoManager }
    }
}

struct TransportBar: View {
    @ObservedObject var controller: SessionController

    var body: some View {
        HStack(spacing: 10) {
            SelectionBadge(controller: controller)
            Divider().frame(height: 18)
            TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                HStack(spacing: 10) {
                    Button { controller.togglePlay() } label: {
                        Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill").frame(width: 18)
                    }
                    .help("Play or pause (Space); from the start of the timeline selection, if any")
                    Toggle(isOn: $controller.loop) { Image(systemName: "repeat") }
                        .toggleStyle(.button)
                        .help("Loop: play the timeline selection (or else the selected song) over and over")
                    Text("\(clock(controller.position)) / \(clock(controller.duration))")
                        .font(.body.monospacedDigit())
                        .frame(minWidth: 120, alignment: .leading)
                }
            }
            Button { controller.goToStart() } label: { Image(systemName: "backward.end.fill") }
                .help("Go to the start")
            Divider().frame(height: 18)
            TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                let inSong = controller.session.songIndex(at: controller.position) != nil
                HStack(spacing: 10) {
                    Button("Split") { controller.splitAtPlayhead() }.disabled(!inSong)
                        .help(inSong ? "Split the song at the playhead (⌘T)" : "Move the playhead into a song to split it")
                    Button("Add") { controller.addSongFromSelection() }.disabled(controller.timeSelection == nil)
                        .help(controller.timeSelection == nil ? "Drag across the tracks to select where a new song is"
                              : "Make a song of the timeline selection (⇧⌘A)")
                }
            }
            Divider().frame(height: 18)
            Button { controller.timeline?.zoom(by: 1 / 1.5) } label: { Image(systemName: "minus.magnifyingglass") }
                .help("Zoom out (⌘-)")
            Button { controller.timeline?.zoom(by: 1.5) } label: { Image(systemName: "plus.magnifyingglass") }
                .help("Zoom in (⌘=)")
            Button { controller.timeline?.zoomToFit() } label: { Image(systemName: "arrow.left.and.right.square") }
                .help("Zoom to fit (⌘0)")
            Toggle(isOn: $controller.follow) { Image(systemName: "arrow.right.to.line") }
                .toggleStyle(.button).help("Follow the playhead while playing")
            Spacer()
            Text(controller.status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}

/// What the track headers and effects are changing: the selected song (in
/// its colour, with ✕ to deselect) or the whole session.
struct SelectionBadge: View {
    @ObservedObject var controller: SessionController

    var body: some View {
        if let i = controller.selectedIndex {
            let song = controller.session.songs[i]
            HStack(spacing: 5) {
                Text(song.name).fontWeight(.semibold).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                Button { controller.deselect() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .help("Deselect the song, to change the whole session (Esc)")
            }
            .foregroundStyle(.black.opacity(0.85))
            .padding(.leading, 10).padding(.trailing, 5).padding(.vertical, 3)
            .frame(width: 170)
            .background(Capsule().fill(Color(nsColor: TimelineNSView.songColor(i, song))))
            .help("Changes to levels, trims and effects are for “\(song.name)” only")
        } else {
            Text("Whole session")
                .foregroundStyle(.secondary)
                .padding(.leading, 10)
                .frame(width: 185, alignment: .leading)
                .padding(.vertical, 3)
                .background(Capsule().strokeBorder(.separator))
                .help("Changes to levels and effects are for the whole session; select a song to change just that song")
        }
    }
}
