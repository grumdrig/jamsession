import JamSessionCore
import SwiftUI

/// The session's songs, in order: name, times, and whether each is shared
/// (exported and published) and fingerprinted (added to the song library).
struct SongList: View {
    @ObservedObject var controller: SessionController
    @ObservedObject var document: SessionDocument

    var body: some View {
        List(selection: Binding(get: { controller.selectedSongID },
                                set: { controller.select($0, seek: true) })) {
            ForEach(document.session.songs) { song in
                SongRow(controller: controller, song: song, number: controller.songNumber(song.id))
                    .tag(song.id)
            }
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

    var body: some View {
        HStack(spacing: 6) {
            Text(number.map(String.init) ?? "–")
                .font(.callout.monospacedDigit()).foregroundStyle(song.share ? .secondary : .tertiary)
                .frame(width: 22, alignment: .trailing)
            EditableName(name: song.name, italic: song.nameGuessed, color: song.nameGuessed ? .orange : .primary,
                         help: "\(song.name)  \(clock(song.start))–\(clock(song.end))  (\(clock(song.length)))\n"
                             + "Double-click to rename") { controller.rename(song.id, to: $0) }
            if song.nameGuessed {
                Button { controller.confirmName(song.id) } label: { Image(systemName: "checkmark.circle") }
                    .buttonStyle(.borderless).foregroundStyle(.orange)
                    .help("The name is a guess from the song library. Confirm it (⌘K), or type the right one.")
            }
            Text(clock(song.length)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .fixedSize()
            LightToggle(symbol: "opticaldisc", isOn: song.share, color: .green,
                        help: "Share: export and publish this song") { controller.setShare(song.id, !song.share) }
            LightToggle(symbol: "touchid", isOn: song.fingerprint, color: .orange,
                        help: "Fingerprint: add this song to the band's song library, for recognising it later") {
                controller.setFingerprint(song.id, !song.fingerprint)
            }
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("Play") { controller.playSong(song.id) }
            Button("Open in Song View") { controller.openSongView(song.id) }
            Button("Merge with Next") { controller.select(song.id); controller.mergeSelected() }
            Divider()
            Button("Delete") { controller.select(song.id); controller.deleteSelected() }
        }
    }
}
