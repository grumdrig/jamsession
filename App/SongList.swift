import JamSessionCore
import SwiftUI

/// The session's songs, in order: name, times, and whether each is shared
/// (exported and published) and fingerprinted (added to the song library).
struct SongList: View {
    @ObservedObject var controller: SessionController
    @ObservedObject var document: SessionDocument

    var body: some View {
        // The active song (the playhead's in it) shows as selected; picking a
        // song moves the playhead to its start.
        List(selection: Binding(get: { controller.activeSongID },
                                set: { if let id = $0 { controller.goToSong(id) } })) {
            ForEach(document.session.songs) { song in
                SongRow(controller: controller, song: song, number: controller.songNumber(song.id),
                        renaming: controller.listRenamingID == song.id)
                    .tag(song.id)
            }
        }
        .contextMenu(forSelectionType: String.self, menu: { _ in }) { ids in
            if let id = ids.first { controller.zoomToSong(id) }   // double-click: zoom to it
        }
        .overlay {
            if document.session.songs.isEmpty {
                Text("No songs yet.\nDrag in the song lane to add one.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
            }
        }
    }
}

struct SongRow: View {
    let controller: SessionController
    let song: Session.Song
    let number: Int?
    let renaming: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(number.map(String.init) ?? "–")
                .font(.callout.monospacedDigit()).foregroundStyle(song.share ? .secondary : .tertiary)
                .frame(width: 22, alignment: .trailing)
            // Excluded from the album: grey.
            EditableName(name: song.name, italic: song.nameGuessed,
                         color: song.nameGuessed ? .orange.opacity(song.share ? 1 : 0.55) : song.share ? .primary : .secondary,
                         help: "\(song.name)  \(clock(song.start))–\(clock(song.end))  (\(clock(song.length)))",
                         doubleClickEdits: false, editRequested: renaming,
                         editEnded: { controller.listRenamingID = nil }) { controller.rename(song.id, to: $0) }
            if song.nameGuessed {
                Button { controller.confirmName(song.id) } label: { Image(systemName: "checkmark.circle") }
                    .buttonStyle(.borderless).foregroundStyle(.orange)
                    .help("The name is a guess from the song library. Confirm it (⌘K), or type the right one.")
            }
            Text(clock(song.length)).font(.caption.monospacedDigit()).foregroundStyle(song.share ? .secondary : .tertiary)
                .fixedSize()
            LightToggle(isOn: song.share, color: .green, help: "Include in album export",
                        toggle: { controller.setShare(song.id, !song.share) }) { IncludeIcon() }
            LightToggle(isOn: song.fingerprint, color: .orange, help: "Fingerprint for future song identification",
                        toggle: { controller.setFingerprint(song.id, !song.fingerprint) }) {
                Image(systemName: "touchid").font(.system(size: 15))
            }
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("Play") { controller.playSong(song.id) }
            Button("Zoom to Song") { controller.zoomToSong(song.id) }
            Button("Rename") { controller.listRenamingID = song.id }
            Button("Merge with Next") { controller.goToSong(song.id); controller.mergeSelected() }
            Divider()
            Button("Delete") { controller.goToSong(song.id); controller.deleteSelected() }
        }
    }
}
