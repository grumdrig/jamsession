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
                SongRow(controller: controller, song: song, number: controller.exportNumber(song.id))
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
                .font(.callout.monospacedDigit()).foregroundStyle(.secondary).frame(width: 22, alignment: .trailing)
            VStack(alignment: .leading, spacing: 1) {
                SongNameField(name: song.name, guessed: song.nameGuessed) { controller.rename(song.id, to: $0) }
                Text("\(clock(song.start))–\(clock(song.end))  ·  \(clock(song.length))")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer(minLength: 2)
            if song.nameGuessed {
                Button { controller.confirmName(song.id) } label: { Image(systemName: "questionmark.circle") }
                    .buttonStyle(.borderless).foregroundStyle(.orange)
                    .help("The name is a guess from the song library. Click to confirm it.")
            }
            Toggle(isOn: Binding(get: { song.fingerprint }, set: { controller.setFingerprint(song.id, $0) })) {
                Image(systemName: "waveform.badge.magnifyingglass")
            }
            .toggleStyle(.button).buttonStyle(.borderless)
            .foregroundStyle(song.fingerprint ? Color.accentColor : .secondary)
            .help(song.fingerprint ? "Learned into the song library (click to leave it out)"
                                   : "Not learned into the song library (click to learn it)")
            Toggle(isOn: Binding(get: { song.share }, set: { controller.setShare(song.id, $0) })) {
                Image(systemName: "square.and.arrow.up")
            }
            .toggleStyle(.button).buttonStyle(.borderless)
            .foregroundStyle(song.share ? Color.accentColor : .secondary)
            .help(song.share ? "Exported and published (click to leave it out)"
                             : "Not exported (click to export it)")
        }
        .opacity(song.share ? 1 : 0.6)
        .contextMenu {
            Button("Play") { controller.playSong(song.id) }
            Button("Merge with Next") { controller.select(song.id); controller.mergeSelected() }
            Divider()
            Button("Delete") { controller.select(song.id); controller.deleteSelected() }
        }
    }
}

/// Edits a name, committing it on Return or when you click away.
struct SongNameField: View {
    let name: String
    let guessed: Bool
    let commit: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name", text: $draft)
            .textFieldStyle(.plain)
            .italic(guessed)
            .focused($focused)
            .onAppear { draft = name }
            .onChange(of: name) { if !focused { draft = name } }
            .onChange(of: focused) { if !focused && draft != name { commit(draft) } }
            .onSubmit { if draft != name { commit(draft) } }
    }
}
