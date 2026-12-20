import JamSessionCore
import SwiftUI

/// A session's window: songs on the left; the transport, timeline and mixer on the right.
struct DocumentWindow: View {
    @ObservedObject var document: SessionDocument
    @StateObject private var controller: SessionController
    /// The song list (the sidebar button or View > Show Sidebar, ⌃⌘S): shown
    /// or hidden as it was when the session was saved (hidden at first).
    @State private var columns: NavigationSplitViewVisibility
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    private let url: URL?

    init(document: SessionDocument, url: URL?) {
        self.document = document
        self.url = url
        _controller = StateObject(wrappedValue: SessionController(document: document, packageURL: url))
        _columns = State(initialValue: document.session.showSongList == true ? .all : .detailOnly)
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SongList(controller: controller, document: document)
                .navigationSplitViewColumnWidth(min: 240, ideal: 300, max: 420)
                .onChange(of: columns) { controller.setShowSongList(columns != .detailOnly) }
        } detail: {
            VStack(spacing: 0) {
                TransportBar(controller: controller, document: document)
                Divider()
                HStack(spacing: 0) {
                    TrackHeaders(controller: controller, document: document)
                    TimelineRepresentable(controller: controller)
                        .overlay(alignment: .top) { StatusToast(status: controller.status) }
                }
                // The selected track's settings, below it, across the headers and the timeline.
                // Between the song lane and the ruler, scrolling with the tracks.
                .overlay(alignment: .topLeading) {
                    if let after = controller.editorAfterIndex, let ti = controller.selectedTrackIndex {
                        Color.clear
                            .overlay(alignment: .topLeading) {
                                TrackEditor(controller: controller, document: document, ti: ti)
                                    .offset(y: CGFloat(after + 1) * TimelineNSView.trackHeight - controller.scrollY)
                            }
                            .clipped()
                            .padding(.top, TimelineNSView.songHeight)
                            .padding(.bottom, TimelineNSView.rulerHeight)
                    }
                }
                // Overriding a song: the headers (and the song's name above them)
                // outlined in its colour, over the track editor too.
                .overlay(alignment: .topLeading) {
                    if let color = controller.songOutline {
                        RoundedRectangle(cornerRadius: 3).strokeBorder(color, lineWidth: 3)
                            .frame(width: TrackHeaders.width)
                            .padding(.bottom, TimelineNSView.rulerHeight)
                            .allowsHitTesting(false)
                    }
                }
                .frame(minHeight: 200)
            }
        }
        .frame(minWidth: 900, minHeight: 560)
        .sheet(isPresented: $controller.showPublish) {
            PublishSheet(controller: controller, document: document)
        }
        .sheet(isPresented: $controller.showSessionSettings) {
            SessionSettingsSheet(controller: controller, document: document)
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
    @ObservedObject var document: SessionDocument

    var body: some View {
        HStack(spacing: 10) {
            masterLevel
            Divider().frame(height: 18)
            // Only the clock is redrawn as it plays: buttons redrawn many times
            // a second can miss clicks.
            Button { controller.togglePlay() } label: {
                Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill").frame(width: 18)
            }
            .help("Play or pause (Space); from the start of the timeline selection, if any")
            Button { controller.loop.toggle() } label: {
                Image(systemName: "repeat")
                    .foregroundStyle(controller.loop ? Color.accentColor : .primary)
                    .padding(.horizontal, 3).padding(.vertical, 1)
                    .background(controller.loop ? Color.accentColor.opacity(0.2) : .clear,
                                in: RoundedRectangle(cornerRadius: 4))
            }
            .help("Loop (\(controller.loop ? "on" : "off")): play the timeline selection (or else the selected song) "
                  + "over and over")
            TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                Text("\(clock(controller.position)) / \(clock(controller.duration))")
                    .font(.body.monospacedDigit())
                    .frame(minWidth: 120, alignment: .leading)
            }
            Button { controller.goToStart() } label: { Image(systemName: "backward.end.fill") }
                .help("Go to the start")
            Divider().frame(height: 18)
            TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                let inSong = controller.session.songIndex(at: controller.position) != nil
                HStack(spacing: 10) {
                    Button("Split") { controller.splitAtPlayhead() }.disabled(!inSong)
                        .help(inSong ? "Split the song at the playhead (⌘T)" : "Move the playhead into a song to split it")
                    Button("Add") { controller.addSongFromSelection() }.disabled(controller.addableSpan == nil)
                        .help(controller.timeSelection == nil ? "Drag across the tracks to select where a new song is"
                              : controller.addableSpan == nil ? "The selection is already in a song"
                              : "Make a song of the timeline selection (the part not in a song already) (⇧⌘A)")
                }
            }
            Divider().frame(height: 18)
            Button { controller.timeline?.zoom(by: 1 / 1.5) } label: { Image(systemName: "minus.magnifyingglass") }
                .help("Zoom out (⌘-)")
            Button { controller.timeline?.zoom(by: 1.5) } label: { Image(systemName: "plus.magnifyingglass") }
                .help("Zoom in (⌘=)")
            Button { controller.timeline?.zoomToFit() } label: { Image(systemName: "arrow.left.and.right.square") }
                .help("Zoom to fit (⌘0)")
            Button { controller.zoomToSong() } label: { Image(systemName: "arrow.right.and.line.vertical.and.arrow.left") }
                .disabled(controller.activeSongID == nil)
                .help("Zoom to the song the playhead's in (⌘2)")
            Toggle(isOn: $controller.follow) { Image(systemName: "arrow.right.to.line") }
                .toggleStyle(.button).help("Follow the playhead while playing")
            Spacer()
            Button("Session Settings…") { controller.showSessionSettings = true }
                .buttonStyle(.bordered)
                .help("The album details, loudness, the rooms the tracks' sends go to, a summary of the "
                      + "session, and the band's default mix (⌥⌘I)")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}


extension TransportBar {
    /// The master: the whole mix's level, with its meter below the slider.
    var masterLevel: some View {
        let master = document.session.master
        return HStack(spacing: 6) {
            Image(systemName: "speaker.wave.2").foregroundStyle(.secondary)
            VStack(spacing: 2) {
                Slider(value: Binding(get: { master.gainDB }, set: { v in controller.update { $0.master.gainDB = v } }),
                       in: -24...0) { editing in
                    if editing { controller.beginContinuousEdit() } else { controller.endContinuousEdit("Change Master Level") }
                }
                .controlSize(.small)
                MeterBar(controller: controller, track: nil)
            }
            .frame(width: 110)
            Text(String(format: "%+.1f dB", master.gainDB)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: 50, alignment: .leading)
                .onTapGesture(count: 2) {   // back to 0 dB
                    controller.modify("Reset Master Level") { $0.master.gainDB = 0 }
                }
        }
        .help("Master level: the whole mix (double-click the value for 0 dB)")
    }
}

/// The controller's message, popped up over the timeline; it fades away when
/// the message is cleared.
struct StatusToast: View {
    let status: String

    var body: some View {
        ZStack {
            if !status.isEmpty {
                Text(status)
                    .font(.callout)
                    .lineLimit(2)
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(radius: 6, y: 2)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    .id(status)
            }
        }
        .padding(.top, 48)
        .animation(.easeInOut(duration: 0.3), value: status)
        .allowsHitTesting(false)
    }
}
