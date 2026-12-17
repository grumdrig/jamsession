import JamSessionCore
import SwiftUI

/// Song view's panel: for the selected song, each track's level in this song
/// and where it comes in and goes out; below, the selected track's effects
/// (which apply to the whole session).
struct SongPanel: View {
    @ObservedObject var controller: SessionController
    @ObservedObject var document: SessionDocument

    var body: some View {
        if let i = controller.selectedIndex {
            let song = document.session.songs[i]
            VStack(spacing: 0) {
                header(song)
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(document.session.tracks) { track in
                            SongTrackStrip(controller: controller, song: song, songIndex: i, track: track,
                                           session: document.session)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                }
                Divider()
                if let ti = document.session.tracks.firstIndex(where: { $0.id == controller.selectedTrackID }) {
                    EffectsPanel(controller: controller, document: document, trackIndex: ti)
                } else {
                    Text("Click a track to see its effects.").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    func header(_ song: Session.Song) -> some View {
        HStack(spacing: 10) {
            Text(song.name).font(.title3.weight(.semibold)).italic(song.nameGuessed).lineLimit(1)
            Text("\(clock(song.start))–\(clock(song.end))").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            Spacer()
            if controller.suggesting { ProgressView().controlSize(.small) }
            Button("Suggest Levels") { controller.suggestLevels() }
                .disabled(controller.suggesting)
                .help("Measure every track in every song, and set each song's track levels to bring it back "
                      + "to the session's usual balance (one undo step)")
            Button("Reset Song") {
                controller.modify("Reset Song Levels") { s in
                    if let i = s.songIndex(song.id) { s.songs[i].tracks = [:] }
                }
            }
            .disabled(song.tracks.isEmpty)
            .help("Put every track back at its session level, playing the whole song")
            Button { controller.closeSongView() } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .help("Back to the session (Esc)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// One track in one song: mute and solo, its level in this song, and its trims.
struct SongTrackStrip: View {
    @ObservedObject var controller: SessionController
    let song: Session.Song
    let songIndex: Int
    let track: Session.Track
    let session: Session

    var selected: Bool { controller.selectedTrackID == track.id }

    var body: some View {
        let offset = song.tracks[track.id]?.gainDB ?? 0
        let trim = session.trim(song: songIndex, track: track.id)
        let trimmed = trim.lowerBound > song.start || trim.upperBound < song.end
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(track.name).font(.headline).lineLimit(1)
                Spacer()
                Toggle("M", isOn: Binding(get: { track.mix.mute }, set: { v in
                    controller.modify(v ? "Mute" : "Unmute") { s in
                        if let i = s.tracks.firstIndex(where: { $0.id == track.id }) { s.tracks[i].mix.mute = v }
                    }
                }))
                .toggleStyle(.button).controlSize(.small).help("Mute (the whole session)")
                Toggle("S", isOn: Binding(get: { controller.soloed.contains(track.id) },
                                          set: { _ in controller.toggleSolo(track.id) }))
                .toggleStyle(.button).controlSize(.small).help("Solo (while listening; not saved)")
            }
            LabeledSlider(controller: controller, label: "In this song", unit: "dB", range: -12...12,
                          value: Binding(get: { offset },
                                         set: { v in controller.update { $0.setSongGain(song: song.id, track: track.id, v) } }),
                          actionName: "Change \(track.name) Song Level")
            Text("Level \(String(format: "%+.1f", track.mix.gainDB + offset)) dB  (session \(String(format: "%+.1f", track.mix.gainDB)))")
                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            HStack(spacing: 4) {
                Text(trimmed ? "Plays \(clock(trim.lowerBound))–\(clock(trim.upperBound))" : "Plays the whole song")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(trimmed ? .primary : .secondary)
                Spacer()
                if trimmed {
                    Button { controller.modify("Reset Trims") { $0.resetTrims(song: song.id, track: track.id) } }
                    label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(.borderless).controlSize(.small)
                    .help("Play the whole song")
                }
            }
            .help("Drag the handles at the song's edges in this track's lane to cut its start or end")
        }
        .frame(width: 170)
        .padding(8)
        .background(selected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? Color.accentColor : .clear, lineWidth: 1.5))
        .contentShape(Rectangle())
        .onTapGesture { controller.selectTrack(track.id) }
    }
}

/// The selected track's effects, large: level and pan, EQ, compression, and
/// the sends to the shared ambience and reverb. They apply to every song.
struct EffectsPanel: View {
    @ObservedObject var controller: SessionController
    @ObservedObject var document: SessionDocument
    let trackIndex: Int

    var mix: Binding<TrackMix> {
        Binding(get: { document.session.tracks[trackIndex].mix },
                set: { m in controller.update { $0.tracks[trackIndex].mix = m } })
    }

    var body: some View {
        let name = document.session.tracks[trackIndex].name
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(name) effects").font(.headline)
                Text("for the whole session").font(.caption).foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 14) {
                group("Level") {
                    slider("Level", \.gainDB, -36...12, "dB")
                    slider("Pan", \.pan, -1...1, "")
                }
                group("EQ") {
                    slider("Low (120 Hz)", \.lowDB, -12...12, "dB")
                    slider("Mid (1 kHz)", \.midDB, -12...12, "dB")
                    slider("High (6 kHz)", \.highDB, -12...12, "dB")
                }
                group("Dynamics") {
                    slider("Compression", \.compression, 0...1, "")
                }
                group("Space") {
                    slider("Ambience", \.ambience, 0...1, "")
                    slider("Reverb", \.reverb, 0...1, "")
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    func group<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        GroupBox(title) {
            VStack(alignment: .leading, spacing: 6, content: content).padding(4)
        }
        .frame(width: 220)
    }

    func slider(_ label: String, _ key: WritableKeyPath<TrackMix, Float>, _ range: ClosedRange<Float>,
                _ unit: String) -> some View {
        LabeledSlider(controller: controller, label: label, unit: unit, range: range,
                      value: mix[dynamicMember: key],
                      actionName: "Change \(document.session.tracks[trackIndex].name) \(label)")
    }
}
