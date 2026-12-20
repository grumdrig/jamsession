import AppKit
import JamSessionCore
import SwiftUI

/// A song's details, popped up from the info button in its title: its
/// number and name (with Confirm for a guessed name), its levels, and where
/// it was last published.
struct SongInfoView: View {
    @ObservedObject var controller: SessionController
    @ObservedObject var document: SessionDocument
    let songID: String

    var body: some View {
        if let si = document.session.songIndex(songID) {
            let song = document.session.songs[si]
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text("Song \(controller.songNumber(song.id).map(String.init) ?? "")")
                        .font(.headline).foregroundStyle(.secondary)
                    Text(song.name).font(.headline).italic(song.nameGuessed)
                        .padding(.horizontal, 8).padding(.vertical, 1)
                        .foregroundStyle(.black.opacity(0.85))
                        .background(Capsule().fill(Color(nsColor: TimelineNSView.songColor(si, song))))
                    Text(clock(song.length)).monospacedDigit().foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if song.nameGuessed {
                        Button("Confirm") { controller.confirmName(song.id) }
                            .controlSize(.small)
                            .help("The name is a guess from the band's song library; confirm it's right (⌘K)")
                    }
                }
                HStack(alignment: .top, spacing: 14) {
                    levels(song)
                    published(song)
                }
            }
            .padding(14)
            .frame(width: 480)
        }
    }

    func levels(_ song: Session.Song) -> some View {
        GroupBox("Levels") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Button("Suggest Levels") { controller.suggestLevels(song: song.id) }
                        .disabled(controller.suggesting)
                        .help("Set this song's track levels to bring it back to the session's usual balance "
                              + "(measured over every song). Song > Suggest Levels with no song selected does every song.")
                    if controller.suggesting { ProgressView().controlSize(.small) }
                }
                Text(song.tracks.isEmpty ? "Every track follows the session's settings"
                     : "\(song.tracks.count) of \(document.session.tracks.count) tracks changed for this song")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .controlSize(.small)
    }

    func published(_ song: Session.Song) -> some View {
        GroupBox("Published") {
            VStack(alignment: .leading, spacing: 6) {
                if let p = song.published {
                    Text(p.date.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                    Text((p.path as NSString).lastPathComponent).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2).truncationMode(.middle)
                        .help(p.path)
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p.path)])
                    }
                    .controlSize(.small)
                } else {
                    Text(song.share ? "Not published yet" : "Not in the album, so not published")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// What a song sounded like, best first; clicking one names the song.
struct IdentifyMatches: View {
    let result: IdentifyResult
    let current: String
    let choose: (String) -> Void

    /// How alike, 0…1: the library's cost is lower for closer songs (0 for the
    /// same recording; unrelated songs mostly cost 0.16–0.2), so 1 − cost/0.2.
    static func match(_ cost: Double) -> Double { max(0, min(1, 1 - cost / 0.2)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(headline).font(.headline)
            ForEach(Array(result.matches.enumerated()), id: \.offset) { i, m in
                let match = Self.match(m.cost)
                Button { choose(m.name) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(m.name).fontWeight(i == 0 && result.guess != nil ? .semibold : .regular)
                            Spacer(minLength: 16)
                            Text("\(Int((match * 100).rounded()))%").font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.quaternary)
                                Capsule().fill(color(i)).frame(width: max(4, g.size.width * match))
                            }
                        }
                        .frame(height: 5)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(m.name == current ? "That's its name already (click to confirm it)" : "Name the song \u{201C}\(m.name)\u{201D}")
            }
            Text("Click a name to use it.").font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(width: 260)
    }

    /// The best match is green when the library is sure, yellow when it might be.
    func color(_ i: Int) -> Color {
        guard i == 0 else { return .secondary }
        switch result.level {
        case "confident": return .green
        case "maybe": return .yellow
        default: return .secondary
        }
    }

    var headline: String {
        switch result.level {
        case "confident": "Sounds like \(result.guess ?? result.matches[0].name)"
        case "maybe": "Might be \(result.guess ?? result.matches[0].name)"
        default: "No clear match"
        }
    }
}
