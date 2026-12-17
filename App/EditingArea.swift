import JamSessionCore
import SwiftUI

/// The editing area, below the timeline. What it shows depends on what's
/// selected:
/// - a track and a song: the track's settings in that song. A song follows
///   the session's setting until it's changed there; the session's setting
///   shows as a mark (▲) under each slider, and ↺ goes back to it.
/// - a track: its settings for the whole session.
/// - a song: the song itself: its name, whether it's shared and
///   fingerprinted, where it was published, and its levels.
/// - neither: the session: the album details, loudness and band mix.
/// - the master: the rooms and the level of the whole mix.
struct EditingArea: View {
    @ObservedObject var controller: SessionController
    @ObservedObject var document: SessionDocument

    var body: some View {
        Group {
            if controller.masterSelected {
                masterView
            } else if let ti = document.session.tracks.firstIndex(where: { $0.id == controller.selectedTrackID }) {
                trackView(ti)
            } else if let si = controller.editingSongIndex {
                songView(si)
            } else {
                sessionView
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(songTint)
    }

    // MARK: the four (and a half) states

    var masterView: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading {
                Image(systemName: "slider.vertical.3")
                Text("Master").font(.headline)
                note("for the whole session: the rooms the tracks' ambience and reverb sends go to, "
                     + "and the level of the whole mix")
            }
            HStack(alignment: .top, spacing: 14) {
                masterGroup
            }
        }
    }

    func trackView(_ ti: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            header(ti)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 14) {
                    if let si = controller.editingSongIndex {
                        trimGroup(si, ti)   // first, so it's never scrolled out of view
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
    }

    func songView(_ si: Int) -> some View {
        let song = document.session.songs[si]
        return VStack(alignment: .leading, spacing: 8) {
            heading {
                Image(systemName: "music.note")
                songCapsule(si)
                note("Click a track's header for its settings in this song; Esc for the whole session.")
            }
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 14) {
                    songInfoGroup(si)
                    songLevelsGroup(song)
                    publishedGroup(si)
                }
                .padding(.bottom, 4)
            }
        }
    }

    var sessionView: some View {
        let s = document.session
        return VStack(alignment: .leading, spacing: 8) {
            heading {
                Image(systemName: "waveform")
                Text(s.title ?? s.destination ?? s.name).font(.headline)
                note("the whole session: click a song's title or a track's header to edit it")
            }
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 14) {
                    GroupBox("Album") {
                        AlbumInfoForm(controller: controller, session: s)
                            .padding(4)
                    }
                    .frame(width: 400)
                    .controlSize(.small)
                    VStack(alignment: .leading, spacing: 14) {
                        GroupBox("Loudness") {
                            LoudnessSetting(controller: controller, master: s.master)
                                .padding(4).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(width: 260)
                        .font(.caption).controlSize(.small)
                        sessionSummary
                    }
                    bandGroup
                }
                .padding(.bottom, 4)
            }
        }
    }

    // MARK: pieces

    func heading<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            content()
            Spacer()
        }
    }

    func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }

    func songCapsule(_ si: Int) -> some View {
        let song = document.session.songs[si]
        return Text(song.name).font(.headline).foregroundStyle(.black.opacity(0.85))
            .padding(.horizontal, 8).padding(.vertical, 1)
            .background(Capsule().fill(Color(nsColor: TimelineNSView.songColor(si, song))))
    }

    /// What the session is: the band, the songs, and how long.
    var sessionSummary: some View {
        let s = document.session
        let shared = s.songs.filter(\.share).count
        return GroupBox("Session") {
            VStack(alignment: .leading, spacing: 4) {
                if let band = controller.bandMixOwner { Text(band).fontWeight(.semibold) }
                Text("\(s.songs.count) songs, \(shared) shared")
                Text("\(s.tracks.count) tracks, \(clock(controller.duration)) recorded")
            }
            .foregroundStyle(.secondary)
            .padding(4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 260)
        .font(.caption)
    }

    /// The song's name, number, times, and whether it's shared and fingerprinted.
    func songInfoGroup(_ si: Int) -> some View {
        let song = document.session.songs[si]
        return GroupBox("Song") {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    Text("Name:").gridColumnAlignment(.trailing)
                    HStack(spacing: 6) {
                        SessionTextField(placeholder: "Name", value: song.name) { v in
                            if let v { controller.rename(song.id, to: v) }
                        }
                        if song.nameGuessed {
                            Button("Confirm") { controller.confirmName(song.id) }
                                .help("The name is the song library's guess; confirm it's right")
                        }
                    }
                }
                if song.nameGuessed {
                    GridRow {
                        Text("")
                        Text("A guess from the band's song library").font(.caption).foregroundStyle(.orange)
                    }
                }
                GridRow {
                    Text("Number:")
                    Text(controller.songNumber(song.id).map { "\($0) of \(document.session.songs.count)" } ?? "")
                        .foregroundStyle(.secondary)
                }
                GridRow {
                    Text("Time:")
                    Text("\(clock(song.start))–\(clock(song.end)), \(clock(song.length)) long")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                GridRow {
                    Text("")
                    Toggle("Share (export and publish)", isOn: Binding(
                        get: { song.share }, set: { controller.setShare(song.id, $0) }))
                }
                GridRow {
                    Text("")
                    Toggle("Fingerprint (add to the band's song library)", isOn: Binding(
                        get: { song.fingerprint }, set: { controller.setFingerprint(song.id, $0) }))
                }
            }
            .padding(4)
        }
        .frame(width: 380)
        .controlSize(.small)
        .font(.callout)
    }

    /// The song's levels: suggest them, identify the song, or start over.
    func songLevelsGroup(_ song: Session.Song) -> some View {
        group("Levels and Identity") {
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
            Text(song.tracks.isEmpty ? "Every track follows the session's settings"
                 : "\(song.tracks.count) of \(document.session.tracks.count) tracks changed for this song")
                .font(.caption).foregroundStyle(.secondary)
        }
        .controlSize(.small)
    }

    /// Where the song was last published.
    func publishedGroup(_ si: Int) -> some View {
        let song = document.session.songs[si]
        return group("Published") {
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
                Text(song.share ? "Not published yet" : "Not shared, so not published")
                    .font(.caption).foregroundStyle(.secondary)
            }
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
                Text("Changes here are for this song only; ▲ marks the session's setting. Click the header again for the song.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("for the whole session; click the header again for the session").font(.caption).foregroundStyle(.secondary)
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

    /// Where the track plays in the selected song.
    func trimGroup(_ si: Int, _ ti: Int) -> some View {
        let s = document.session, song = s.songs[si], track = s.tracks[ti]
        let trim = s.trim(song: si, track: track.id)
        let trimmed = trim.lowerBound > song.start || trim.upperBound < song.end
        return group("In This Song") {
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
            Button("Reset Track in Song") {
                controller.modify("Reset \(track.name) in Song") { s in
                    if let i = s.songIndex(song.id) { s.songs[i].tracks[track.id] = nil }
                }
            }
            .controlSize(.small)
            .disabled(song.tracks[track.id] == nil)
            .help("This track back to the session's settings in this song, playing the whole song")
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
