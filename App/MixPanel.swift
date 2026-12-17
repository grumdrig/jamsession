import JamSessionCore
import SwiftUI

/// The selected track's effects, large, along the bottom. In session view they
/// set the track for the whole session (and the master); in song view, for
/// the selected song: a song follows the session's setting until it's changed
/// there, the session's setting shows as a mark (▲) under each slider, and ↺
/// goes back to it.
struct MixPanel: View {
    @ObservedObject var controller: SessionController
    @ObservedObject var document: SessionDocument

    var body: some View {
        if controller.masterSelected {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "slider.vertical.3")
                    Text("Master").font(.headline)
                    Text("for the whole session: the rooms the tracks' ambience and reverb sends go to, "
                         + "and the level of the whole mix").font(.caption).foregroundStyle(.secondary)
                }
                HStack(alignment: .top, spacing: 14) {
                    masterGroup
                    bandGroup
                    publishingGroup
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if let ti = document.session.tracks.firstIndex(where: { $0.id == controller.selectedTrackID }) {
            VStack(alignment: .leading, spacing: 8) {
                header(ti)
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 14) {
                        if let si = controller.editingSongIndex {
                            songGroup(si, ti)   // first, so it's never scrolled out of view
                        }
                        if !controller.hasAudio(track: ti) {
                            Text("No audio in this song: nothing to set.")
                                .foregroundStyle(.secondary).frame(width: 220, alignment: .leading).padding(.top, 20)
                        } else {
                        group("Level") {
                            slider(ti, "Level", \.gainDB, -36...12, "dB")
                            slider(ti, "Pan", \.pan, -1...1, "")
                        }
                        group("EQ") {
                            slider(ti, "Low (120 Hz)", \.lowDB, -12...12, "dB")
                            slider(ti, "Mid (1 kHz)", \.midDB, -12...12, "dB")
                            slider(ti, "High (6 kHz)", \.highDB, -12...12, "dB")
                        }
                        group("Dynamics") {
                            slider(ti, "Compression", \.compression, 0...1, "")
                        }
                        group("Space") {
                            slider(ti, "Ambience", \.ambience, 0...1, "")
                            slider(ti, "Reverb", \.reverb, 0...1, "")
                        }
                        }
                    }
                    .padding(.bottom, 4)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(songTint)
        } else {
            Text("Click a track's header (or the master) to see its settings.").foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// A wash of the selected song's colour behind its settings.
    var songTint: Color {
        guard let si = controller.editingSongIndex else { return .clear }
        return Color(nsColor: TimelineNSView.songColor(si, document.session.songs[si])).opacity(0.12)
    }

    func header(_ ti: Int) -> some View {
        let track = document.session.tracks[ti]
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            InstrumentIcon(instrument: track.shownInstrument).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            Text(track.name).font(.headline)
            if let si = controller.editingSongIndex {
                let song = document.session.songs[si]
                Text("in")
                    .font(.headline).foregroundStyle(.secondary)
                Text(song.name).font(.headline).foregroundStyle(.black.opacity(0.85))
                    .padding(.horizontal, 8).padding(.vertical, 1)
                    .background(Capsule().fill(Color(nsColor: TimelineNSView.songColor(si, song))))
                Text("Changes here are for this song only; ▲ marks the session's setting. Esc to change the whole session.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("for the whole session").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    func group<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        GroupBox(title) {
            VStack(alignment: .leading, spacing: 8, content: content).padding(4)
        }
        .frame(width: 220)
    }

    func slider(_ ti: Int, _ label: String, _ key: WritableKeyPath<TrackMix, Float>,
                _ range: ClosedRange<Float>, _ unit: String) -> some View {
        let inSong = controller.editingSongIndex != nil
        return LabeledSlider(
            controller: controller, label: label, unit: unit, range: range,
            value: Binding(get: { controller.mix(track: ti)[keyPath: key] },
                           set: { controller.setValue(track: ti, key, $0) }),
            actionName: "Change \(document.session.tracks[ti].name) \(label)",
            marker: inSong ? document.session.tracks[ti].mix[keyPath: key] : nil,
            overridden: controller.overrides(track: ti, key),
            reset: inSong ? { controller.resetValue(track: ti, key) } : nil)
    }

    /// Song view: where the track plays in the song, and the song's levels.
    func songGroup(_ si: Int, _ ti: Int) -> some View {
        let s = document.session, song = s.songs[si], track = s.tracks[ti]
        let trim = s.trim(song: si, track: track.id)
        let trimmed = trim.lowerBound > song.start || trim.upperBound < song.end
        return group("This Song") {
            HStack(spacing: 4) {
                Text(trimmed ? "Plays \(clock(trim.lowerBound))–\(clock(trim.upperBound))" : "Plays the whole song")
                    .font(.caption.monospacedDigit())
                Spacer()
                if trimmed {
                    Button { controller.modify("Reset Trims") { $0.resetTrims(song: song.id, track: track.id) } }
                    label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(.borderless).controlSize(.mini).help("Play the whole song")
                }
            }
            .help("Drag the handles at the song's edges in the track's lane to cut its start or end")
            HStack(spacing: 6) {
                Button("Suggest Levels") { controller.suggestLevels(song: song.id) }
                    .disabled(controller.suggesting)
                    .help("Set this song's track levels to bring it back to the session's usual balance "
                          + "(measured over every song). Song > Suggest Levels with no song selected does every song.")
                if controller.suggesting { ProgressView().controlSize(.small) }
            }
            HStack(spacing: 6) {
                Button("Identify Song") { controller.identifySong(song.id) }
                    .disabled(controller.identifying != nil)
                    .help("Compare the song with the fingerprints of the band's known songs")
                    .popover(isPresented: Binding(get: { controller.identified?.song == song.id },
                                                  set: { if !$0 { controller.identified = nil } }),
                             arrowEdge: .bottom) {
                        if let r = controller.identified?.result {
                            IdentifyMatches(result: r, current: song.name) { name in
                                controller.rename(song.id, to: name)
                                controller.identified = nil
                            }
                        }
                    }
                if controller.identifying == song.id { ProgressView().controlSize(.small) }
            }
            Button("Reset Song") {
                controller.modify("Reset Song") { s in
                    if let i = s.songIndex(song.id) { s.songs[i].tracks = [:] }
                }
            }
            .disabled(song.tracks.isEmpty)
            .help("Every track back to the session's settings, playing the whole song")
        }
    }

    /// The band's default mix: what new sessions start with.
    var bandGroup: some View {
        let found = controller.bandMix
        return GroupBox("Band Default Mix") {
            VStack(alignment: .leading, spacing: 8) {
                if let owner = controller.bandMixOwner {
                    switch found?.1 {
                    case .saved?:
                        let date = found?.0.saved.map { $0.formatted(date: .abbreviated, time: .omitted) }
                        Text("\(owner)'s, saved \(date ?? "before")").foregroundStyle(.secondary)
                        Button("Use Band Default") { controller.useBandMix() }
                            .help("Give the tracks the band's default levels, pans, effects, instruments and order, "
                                  + "and its master (one undo step)")
                    case .reaper?:
                        Text("\(owner) has none saved yet; its REAPER template has levels, pans and sends")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Button("Use REAPER Template Mix") { controller.useBandMix() }
                            .help("Levels, pans, mutes and ambience/reverb sends from the band's template.RPP. "
                                  + "Its plugins (ReaComp, ReaEQ…) can't be read, so levels may need adjusting.")
                    case nil:
                        Text("\(owner) has none saved yet").foregroundStyle(.secondary)
                    }
                    Button("Save as Band Default…") { controller.saveBandMix() }
                        .help("New sessions of the band will start with this mix")
                } else {
                    Text("This session has no band").foregroundStyle(.secondary)
                }
            }
            .padding(4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 220)
        .font(.caption)
        .controlSize(.small)
    }

    /// The session's album details and loudness, used when publishing.
    var publishingGroup: some View {
        let s = document.session
        return GroupBox("Publishing") {
            VStack(alignment: .leading, spacing: 8) {
                (Text("Album: ").foregroundStyle(.secondary) + Text(s.title ?? s.destination ?? s.name).fontWeight(.semibold))
                    .lineLimit(1)
                Text("Recorded \(s.date)" + (s.disc.map { ", disc \($0)" } ?? ""))
                    .foregroundStyle(.secondary)
                if let notes = s.notes { Text(notes).foregroundStyle(.secondary).lineLimit(2) }
                LoudnessSetting(controller: controller, master: s.master)
                Button("Album Info…") { controller.showAlbumInfo = true }
                    .help("The album's date, title, folder, disc and notes (⌥⌘I)")
            }
            .padding(4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 300)
        .font(.caption)
        .controlSize(.small)
    }

    var masterGroup: some View {
        group("Rooms and Level") {
            Picker("Ambience", selection: Binding(get: { document.session.master.ambienceRoom },
                                                  set: { v in controller.modify("Change Ambience Room") { $0.master.ambienceRoom = v } })) {
                ForEach(reverbRooms, id: \.1) { Text($0.0).tag($0.1) }
            }
            Picker("Reverb", selection: Binding(get: { document.session.master.reverbRoom },
                                                set: { v in controller.modify("Change Reverb Room") { $0.master.reverbRoom = v } })) {
                ForEach(reverbRooms, id: \.1) { Text($0.0).tag($0.1) }
            }
            LabeledSlider(controller: controller, label: "Master level", unit: "dB", range: -24...0,
                          value: Binding(get: { document.session.master.gainDB },
                                         set: { v in controller.update { $0.master.gainDB = v } }))
        }
        .font(.caption)
        .controlSize(.small)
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
                .disabled(m.name == current)
                .help(m.name == current ? "That's its name already" : "Name the song \u{201C}\(m.name)\u{201D}")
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
