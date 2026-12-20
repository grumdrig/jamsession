import JamSessionCore
import SwiftUI

/// The editing area, below the timeline. What it shows depends on what's
/// selected:
/// - a track and a song: the track's settings in that song. A song follows
///   the session's setting until it's changed there; the session's setting
///   shows as a tick on each knob's arc, and ↺ goes back to it.
/// - a track: its settings for the whole session.
/// - a song: the song itself: its name, whether it's shared and
///   fingerprinted, where it was published, and its levels.
/// - neither: the session: the album details, a summary and the band mix.
///   (Loudness is in the Publish dialog.)
/// (The master's settings are always shown, to its left.)
struct EditingArea: View {
    @ObservedObject var controller: SessionController
    @ObservedObject var document: SessionDocument

    var body: some View {
        Group {
            if let ti = document.session.tracks.firstIndex(where: { $0.id == controller.selectedTrackID }) {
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

    // MARK: the four states

    func trackView(_ ti: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            header(ti)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 14) {
                    if !controller.hasAudio(track: ti) {
                        Text("No audio in this song: nothing to set.")
                            .foregroundStyle(.secondary).frame(width: 220, alignment: .leading).padding(.top, 20)
                    } else {
                        if document.session.tracks[ti].mix.advancedEQ {
                            GroupBox {
                                AdvancedEQView(controller: controller, document: document, ti: ti).padding(4)
                            } label: {
                                HStack(spacing: 8) {
                                    Text("EQ")
                                    advancedToggle(ti)
                                    Text(controller.editingSongIndex != nil ? "applies to whole track" : "")
                                        .font(.caption).foregroundStyle(.secondary)
                                    Spacer()
                                    Button("Flat") { controller.resetEQBands(track: ti) }
                                        .controlSize(.mini).font(.caption)
                                        .disabled(document.session.tracks[ti].mix.bands == ParametricEQ.defaults)
                                        .help("Back to the eight bands, flat")
                                }
                                .frame(width: AdvancedEQView.size.width)
                            }
                        } else {
                            GroupBox {
                                HStack(alignment: .top, spacing: 6) {
                                    knob(ti, "120 Hz", \.lowDB, -12...12, centered: true, help: "Low: a shelf at 120 Hz")
                                    knob(ti, "1 kHz", \.midDB, -12...12, centered: true, help: "Mid: a bell at 1 kHz")
                                    knob(ti, "6 kHz", \.highDB, -12...12, centered: true, help: "High: a shelf at 6 kHz")
                                }
                                .padding(4)
                            } label: {
                                HStack(spacing: 8) { Text("EQ"); Spacer(); advancedToggle(ti) }
                            }
                            .fixedSize()
                        }
                        knobGroup("Dynamics") {
                            knob(ti, "Compression", \.compression, 0...1, help: "None to heavy, with make-up gain",
                                 activity: { controller.dynamicsActivity(ti).compressing },
                                 activityHelp: "Lit while the compressor is turning the track down")
                            knob(ti, "Noise Gate", \.gate, 0...1,
                                 help: "Silences the track when it's quiet (hum, bleed from other instruments): "
                                     + "more closes it at louder levels, up to -30 dB",
                                 activity: { controller.dynamicsActivity(ti).gating },
                                 activityHelp: "Lit while the gate is closed, silencing the track")
                        }
                        knobGroup("Space") {
                            knob(ti, "Ambience", \.ambience, 0...1, help: "How much goes to the master's ambience room")
                            knob(ti, "Reverb", \.reverb, 0...1, help: "How much goes to the master's reverb room")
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
            songHeader(si)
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
                Text(s.albumTitle).font(.headline)
            }
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 14) {
                    GroupBox("Album") {
                        AlbumInfoForm(controller: controller, session: s)
                            .padding(4)
                    }
                    .frame(width: 400)
                    .controlSize(.small)
                    sessionSummary.frame(width: 260)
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


    /// What the session is: the band, the songs, and how long.
    var sessionSummary: some View {
        let s = document.session
        let shared = s.songs.filter(\.share).count
        return GroupBox("Session") {
            VStack(alignment: .leading, spacing: 4) {
                if let band = controller.bandMixOwner { Text(band).fontWeight(.semibold) }
                Text("\(s.songs.count) songs, \(shared) shared")
                Text("\(s.tracks.count) tracks, \(clock(controller.duration)) recorded")
                let present = controller.sourcesPresent
                Button("Move R16 Recording to Trash…") { controller.trashSources() }
                    .disabled(present.isEmpty)
                    .controlSize(.small)
                    .padding(.top, 4)
                    .help(present.isEmpty ? "The R16 recording isn't there any more (or its drive isn't connected)."
                                          : "Moves " + present.map { $0.path(percentEncoded: false) }.joined(separator: ", ")
                                            + " to the Trash. The session keeps its own copy of the audio.")
            }
            .foregroundStyle(.secondary)
            .padding(4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 260)
        .font(.caption)
    }

    /// The song's name, number, times, and whether it's shared and fingerprinted.
    /// "Song 13 [G Thing] 🔍 (3:45)": the number, the name in the song's
    /// colour (double-click it, or Song > Rename ⌘R, to rename), Identify,
    /// and the length.
    func songHeader(_ si: Int) -> some View {
        let song = document.session.songs[si]
        return HStack(alignment: .center, spacing: 8) {
            Text("Song \(controller.songNumber(song.id).map(String.init) ?? "")")
                .font(.headline).foregroundStyle(.secondary)
                .help("The song's number in the session (shared or not)")
            EditableName(name: song.name, font: .headline, italic: song.nameGuessed,
                         color: .black.opacity(0.85), help: "Double-click to rename (⌘R)", fill: false,
                         editRequested: controller.renamingSongID == song.id,
                         editEnded: { controller.renamingSongID = nil }) { controller.rename(song.id, to: $0) }
                .padding(.horizontal, 8).padding(.vertical, 1)
                .background(Capsule().fill(Color(nsColor: TimelineNSView.songColor(si, song))))
                .fixedSize()
            identifyButton(song)
            if song.nameGuessed {
                Button("Confirm") { controller.confirmName(song.id) }
                    .controlSize(.small)
                    .help("The name is a guess from the band's song library; confirm it's right (⌘K)")
            }
            Text(clock(song.length)).monospacedDigit().foregroundStyle(.secondary)
            Spacer()
        }
    }

    func songInfoGroup(_ si: Int) -> some View {
        let song = document.session.songs[si]
        return GroupBox("Publishing") {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    Text("")
                    HStack(spacing: 14) {
                        fadeSlider(si, out: false)
                        fadeSlider(si, out: true)
                    }
                }
                GridRow {
                    Text("")
                    Toggle("Include in album export", isOn: Binding(
                        get: { song.share }, set: { controller.setShare(song.id, $0) }))
                }
                GridRow {
                    Text("")
                    Toggle("Fingerprint for future song identification", isOn: Binding(
                        get: { song.fingerprint }, set: { controller.setFingerprint(song.id, $0) }))
                }
            }
            .padding(4)
        }
        .frame(width: 420)
        .controlSize(.small)
        .font(.callout)
    }

    /// Compares the song with the band's known songs; the matches pop up
    /// from it, and clicking one names the song.
    func identifyButton(_ song: Session.Song) -> some View {
        Button { controller.identifySong(song.id) } label: {
            if controller.identifying == song.id {
                ProgressView().controlSize(.mini).frame(width: 16)
            } else {
                Image(systemName: "waveform.badge.magnifyingglass").frame(width: 16)
            }
        }
        .disabled(controller.identifying != nil)
        .help("Identify Song: compare it with the fingerprints of the band's known songs")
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
    }

    /// How long the song fades in or out over (published, and played while
    /// it's selected), with a button that plays its first or last 5 seconds
    /// (by selecting them, then playing the selection).
    func fadeSlider(_ si: Int, out: Bool) -> some View {
        let song = document.session.songs[si], id = song.id
        return HStack(alignment: .bottom, spacing: 4) {
            LabeledSlider(controller: controller, label: out ? "Fade Out" : "Fade In", unit: "s", range: 0...5,
                          value: Binding(get: { Float(out ? song.fadeOut : song.fadeIn) },
                                         set: { v in controller.update { s in
                                             guard let i = s.songIndex(id) else { return }
                                             if out { s.songs[i].fadeOut = Double(v) } else { s.songs[i].fadeIn = Double(v) }
                                         } }),
                          actionName: out ? "Change Fade Out" : "Change Fade In")
                .frame(width: 130)
            Button { controller.testFade(id, out: out) } label: { Image(systemName: "play.circle") }
                .buttonStyle(.borderless)
                .help(out ? "Play the song's last 5 seconds" : "Play the song's first 5 seconds")
        }
    }

    /// The song's levels.
    func songLevelsGroup(_ song: Session.Song) -> some View {
        group("Levels") {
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
            Text(controller.withPartner(ti).map { document.session.tracks[$0].name }.joined(separator: " + "))
                .font(.headline)
            if let si = controller.editingSongIndex {
                let song = document.session.songs[si]
                Text("in")
                    .font(.headline).foregroundStyle(.secondary)
                EditableName(name: song.name, font: .headline, italic: song.nameGuessed,
                             color: .black.opacity(0.85), help: "Double-click to rename", fill: false) {
                    controller.rename(song.id, to: $0)
                }
                .padding(.horizontal, 8).padding(.vertical, 1)
                .background(Capsule().fill(Color(nsColor: TimelineNSView.songColor(si, song))))
                .fixedSize()
            }
            Spacer()
        }
    }

    func advancedToggle(_ ti: Int) -> some View {
        Toggle("Advanced", isOn: Binding(get: { document.session.tracks[ti].mix.advancedEQ },
                                         set: { controller.setAdvancedEQ(track: ti, $0) }))
            .toggleStyle(.switch).controlSize(.mini).font(.caption)
            .help("An eight-band EQ you shape on a graph over the track's spectrum, instead of the three "
                  + "knobs. It applies to the whole track, in every song (the knobs' song settings don't apply while it's on).")
    }

    func group<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        GroupBox(title) {
            VStack(alignment: .leading, spacing: 8, content: content).padding(4)
        }
        .frame(width: 220)
    }

    func knobGroup<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        GroupBox(title) {
            HStack(alignment: .top, spacing: 6, content: content).padding(4)
        }
        .fixedSize()
    }

    /// A knob for one of the track's settings (in song view, the song's).
    /// 0...1 settings show as a percentage, others in dB.
    func knob(_ ti: Int, _ label: String, _ key: WritableKeyPath<TrackMix, Float>,
              _ range: ClosedRange<Float>, centered: Bool = false, help: String,
              activity: (() -> Bool)? = nil, activityHelp: String = "") -> some View {
        let inSong = controller.editingSongIndex != nil
        let format: (Float) -> String = range == 0...1 ? { String(format: "%.0f%%", $0 * 100) }
                                                       : { String(format: "%+.1f dB", $0) }
        return LabeledKnob(
            controller: controller, label: label,
            value: Binding(get: { controller.mix(track: ti)[keyPath: key] },
                           set: { controller.setValue(track: ti, key, $0) }),
            range: range, centered: centered,
            marker: inSong ? document.session.tracks[ti].mix[keyPath: key] : nil,
            overridden: controller.overrides(track: ti, key),
            actionName: "Change \(document.session.tracks[ti].name) \(label)",
            format: format,
            reset: { controller.resetValue(track: ti, key) },
            activity: activity, activityHelp: activityHelp)
            .help(help + ". Drag up or down to turn (Option: finely); double-click "
                  + (inSong ? "for the session's setting" : "to reset"))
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
