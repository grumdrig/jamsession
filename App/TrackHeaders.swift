import JamSessionCore
import SwiftUI

/// The headers to the left of the timeline: each track (instrument, name,
/// mute, solo, level, pan and a meter). They scroll up and down with the tracks but not sideways. With a
/// song selected, mute, level and pan are that song's. Drag a track's header to
/// reorder it; click a selected header to deselect it.
struct TrackHeaders: View {
    @ObservedObject var controller: SessionController
    @ObservedObject var document: SessionDocument
    static let width: CGFloat = 220

    var body: some View {
        // The song lane's header and the space beside the ruler stay put;
        // the tracks' headers scroll with the tracks between them.
        VStack(spacing: 0) {
            SongLaneHeader(controller: controller)
                .frame(height: TimelineNSView.songHeight)
            VStack(spacing: 0) {
                ForEach(Array(document.session.tracks.enumerated()), id: \.element.id) { i, track in
                    TrackHeader(controller: controller, track: track, index: i, mix: controller.mix(track: i))
                        .frame(height: TimelineNSView.trackHeight)
                    if controller.editorAfterIndex == i {
                        Color.clear.frame(height: TimelineNSView.editorHeight)   // under the track editor
                    }
                }
                Color.clear   // below the tracks: clicking deselects the track
                    .frame(height: 2000)
                    .contentShape(Rectangle())
                    .onTapGesture { controller.selectTrack(nil) }
            }
            .offset(y: -controller.scrollY)
            // minHeight 0: stay the space's height, top-aligned, rather than overflowing it.
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            .clipped()
            Color(nsColor: .windowBackgroundColor)   // beside the time ruler
                .frame(height: TimelineNSView.rulerHeight)
                .overlay(alignment: .top) { Divider() }
        }
        .frame(width: Self.width)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .trailing) { Divider() }
    }
}

/// Beside the song lane: Override global settings, and what the track
/// headers and editor are showing and changing: the active song's own
/// settings ("for [song]"), or the whole session's.
struct SongLaneHeader: View {
    @ObservedObject var controller: SessionController

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle("Override global settings", isOn: $controller.overrideSongs)
                .toggleStyle(.checkbox)
                .font(.callout)
                .help("Change the settings of the song the playhead's in (its levels, mutes, pans, effects and "
                      + "trims), rather than the whole session's")
            HStack(spacing: 4) {
                if let si = controller.editingSongIndex {
                    let song = controller.session.songs[si]
                    Text("for").foregroundStyle(.secondary)
                    Text(song.name).italic(song.nameGuessed).lineLimit(1)
                        .padding(.horizontal, 7).padding(.vertical, 1)
                        .foregroundStyle(.black.opacity(0.85))
                        .background(Capsule().fill(Color(nsColor: TimelineNSView.songColor(si, song))))
                } else {
                    Text("Session").foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            .padding(.leading, 20)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// How a selected header stands out: a stronger accent wash and a bar at its
/// leading edge.
struct SelectedHeaderStyle: ViewModifier {
    let selected: Bool
    func body(content: Content) -> some View {
        content
            .background(selected ? Color.accentColor.opacity(0.30) : Color.clear)
            .overlay(alignment: .leading) {
                if selected { Rectangle().fill(Color.accentColor).frame(width: 4) }
            }
    }
}

/// The master, along the bottom: its meter (under the track headers), then
/// the whole mix's level, the rooms the tracks' ambience and reverb sends go
/// to, and Session Settings.
struct MasterBar: View {
    @ObservedObject var controller: SessionController
    @ObservedObject var document: SessionDocument

    var body: some View {
        let master = document.session.master
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {   // under the track headers: what it is, and its meter
                HStack(spacing: 6) {
                    Image(systemName: "slider.vertical.3").frame(width: 20)
                    Text("Master").font(.callout.weight(.semibold))
                }
                MeterBar(controller: controller, track: nil)
            }
            .padding(.horizontal, 8)
            .frame(width: TrackHeaders.width)
            .overlay(alignment: .trailing) { Divider() }
            HStack(spacing: 6) {
                Text("Level")
                Slider(value: Binding(get: { master.gainDB }, set: { v in controller.update { $0.master.gainDB = v } }),
                       in: -24...0) { editing in
                    if editing { controller.beginContinuousEdit() } else { controller.endContinuousEdit("Change Master Level") }
                }
                .frame(width: 140)
                Text(String(format: "%+.1f dB", master.gainDB)).monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: 52, alignment: .leading)
                    .onTapGesture(count: 2) {   // back to 0 dB
                        controller.modify("Reset Master Level") { $0.master.gainDB = 0 }
                    }
            }
            .help("The level of the whole mix (double-click the value for 0 dB)")
            Picker("Ambience", selection: Binding(get: { master.ambienceRoom },
                                                  set: { v in controller.modify("Change Ambience Room") { $0.master.ambienceRoom = v } })) {
                ForEach(reverbRooms, id: \.1) { Text($0.0).tag($0.1) }
            }
            .fixedSize()
            .help("The room the tracks' ambience sends go to")
            Picker("Reverb", selection: Binding(get: { master.reverbRoom },
                                                set: { v in controller.modify("Change Reverb Room") { $0.master.reverbRoom = v } })) {
                ForEach(reverbRooms, id: \.1) { Text($0.0).tag($0.1) }
            }
            .fixedSize()
            .help("The room the tracks' reverb sends go to")
            Spacer()
            Button("Session Settings…") { controller.showSessionSettings = true }
                .help("The album details, loudness, a summary of the session, and the band's default mix (⌥⌘I)")
                .padding(.trailing, 12)
        }
        .font(.caption)
        .controlSize(.small)
        .padding(.vertical, 6)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct TrackHeader: View {
    @ObservedObject var controller: SessionController
    let track: Session.Track
    let index: Int
    let mix: TrackMix
    @State private var dragging = false        // the level slider
    @State private var dropTarget = false

    static let knobSize: CGFloat = 28
    var selected: Bool { controller.isSelected(track: track.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Menu {
                    ForEach(Session.Instrument.allCases, id: \.self) { inst in
                        Button(inst.title + (inst == track.shownInstrument ? "  ✓" : "")) {
                            controller.modify("Change Instrument") { $0.tracks[index].instrument = inst }
                        }
                    }
                } label: {
                    InstrumentIcon(instrument: track.shownInstrument)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("The instrument (click to change)")
                EditableName(name: track.name, font: .callout.weight(.medium),
                             help: "Double-click to rename",
                             singleClick: { controller.toggleTrack(track.id) }) { controller.renameTrack(index, to: $0) }
            }
            if !controller.hasAudio(track: index) {
                Text("No audio in this song").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help("This track is silent in this song (an unplugged mic?), so it has nothing to mix here")
            } else {
            HStack(spacing: 4) {
                Toggle("M", isOn: Binding(get: { mix.mute }, set: { controller.setMute(track: index, $0) }))
                    .toggleStyle(.button).controlSize(.mini)
                    .help(controller.songEditing ? "Mute in this song" : "Mute")
                Toggle("S", isOn: Binding(get: { controller.soloed.contains(track.id) },
                                          set: { _ in controller.toggleSolo(track.id) }))
                    .toggleStyle(.button).controlSize(.mini)
                    .help("Solo (while listening; not saved)")
                Slider(value: Binding(get: { mix.gainDB }, set: { controller.setValue(track: index, \.gainDB, $0) }),
                       in: -36...12) { editing in
                    dragging = editing
                    if editing { controller.beginContinuousEdit() }
                    else { controller.endContinuousEdit("Change \(track.name) Level") }
                }
                .controlSize(.mini)
                .tint(controller.overrides(track: index, \.gainDB) ? .orange : nil)
                .help((controller.songEditing ? "Level in this song: " : "Level: ")
                      + String(format: "%+.1f dB", mix.gainDB)
                      + (controller.overrides(track: index, \.gainDB) ? " (differs from the session's; orange)" : ""))
                .overlay(alignment: .topTrailing) {
                    if dragging {
                        Text(String(format: "%+.1f dB", mix.gainDB))
                            .font(.caption2.monospacedDigit().weight(.medium))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(.regularMaterial, in: Capsule())
                            .offset(y: -16)
                            .fixedSize()
                    }
                }
                if let p = controller.session.partner(index) {   // in the knob's place: panned hard left or right
                    HStack(spacing: 1) {
                        Image(systemName: "link")
                        Text(p > index ? "L" : "R").fontWeight(.semibold)
                    }
                    .font(.caption2).foregroundStyle(.secondary)
                    .frame(width: Self.knobSize, height: 20)
                    .help("Linked with \(controller.session.tracks[p].name) as a stereo pair, panned hard "
                          + (p > index ? "left" : "right") + ": its other settings change with it, "
                          + "but each has its own level (Control-click to unlink)")
                } else {
                    let overridden = controller.overrides(track: index, \.pan)
                    Knob(controller: controller,
                         value: Binding(get: { mix.pan }, set: { controller.setValue(track: index, \.pan, $0) }),
                         range: -1...1, centered: true, tint: overridden ? .orange : .accentColor,
                         size: Self.knobSize, actionName: "Change \(track.name) Pan", format: Knob.panText,
                         reset: { controller.resetValue(track: index, \.pan) })
                        .frame(height: 20)   // the arc can reach over the rows above and below
                        .help((controller.songEditing ? "Pan in this song: " : "Pan: ") + Knob.panText(mix.pan)
                              + (overridden ? " (differs from the session's; orange)" : "")
                              + ". Drag up or down to turn; double-click to centre"
                              + (controller.songEditing ? " (to the session's)" : ""))
                }
            }
            MeterBar(controller: controller, track: index)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(maxHeight: .infinity)
        .modifier(SelectedHeaderStyle(selected: selected))
        .overlay(alignment: .bottom) {   // none above the track editor: one with it
            if controller.editorAfterIndex != index { Divider() }
        }
        .overlay(alignment: dropEdge) {
            if dropTarget { Rectangle().fill(Color.accentColor).frame(height: 3) }
        }
        .contentShape(Rectangle())
        // Not simultaneous: the mute and solo buttons, the slider and the
        // instrument menu take their own clicks without changing the selection.
        .onTapGesture {   // not the second click of a double-click (renaming)
            if (NSApp.currentEvent?.clickCount ?? 1) < 2 { controller.toggleTrack(track.id) }
        }
        .opacity(mix.mute || !controller.hasAudio(track: index) ? 0.55 : 1)
        .contextMenu {
            if controller.session.partner(index) != nil {
                Button("Unlink Stereo Pair") { controller.unlinkTrack(index) }
            } else {
                if let other = controller.linkNeighbour(index) {
                    Button("Link with \(controller.session.tracks[other].name) as Stereo Pair") { controller.linkTrack(index) }
                }
            }
        }
        .onDrag {
            controller.draggingTrackID = track.id
            return NSItemProvider(object: track.id as NSString)
        }
        .onDrop(of: [.plainText], isTargeted: $dropTarget) { _ in
            guard let id = controller.draggingTrackID, id != track.id,
                  let from = controller.session.tracks.firstIndex(where: { $0.id == id }) else { return false }
            controller.moveTrack(id, to: from < index ? index + 1 : index)   // takes this track's place
            controller.draggingTrackID = nil
            return true
        }
    }

    /// Where the dragged track will go: below this one if it comes from above.
    var dropEdge: Alignment {
        guard let id = controller.draggingTrackID,
              let from = controller.session.tracks.firstIndex(where: { $0.id == id }) else { return .top }
        return from < index ? .bottom : .top
    }
}

/// A name that's edited in place after a double-click; Return or clicking
/// away commits it, Escape cancels.
struct EditableName: View {
    let name: String
    var font: Font = .body
    var italic = false
    var color: Color = .primary
    var help = "Double-click to rename"
    var doubleClickEdits = true
    /// Whether the name takes the width it's offered (else just its own).
    var fill = true
    /// Starts editing when it becomes true (e.g. from a Rename menu item).
    var editRequested = false
    var editEnded: () -> Void = {}
    /// A single click on the name (it takes the click from the views around it).
    var singleClick: (() -> Void)?
    let commit: (String) -> Void
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if editing {
                TextField("Name", text: $draft)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit { finish(save: true) }
                    .onExitCommand { finish(save: false) }
                    .onChange(of: focused) { if !focused { finish(save: true) } }
                    .onAppear { draft = name; focused = true }
                    .frame(minWidth: fill ? nil : 220)
            } else {
                Text(name)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: fill ? .infinity : nil, alignment: .leading)
                    .contentShape(Rectangle())
                    // The click count rather than a double-tap gesture, which would hold up
                    // single clicks around it (selecting a track) until a second click could come.
                    .simultaneousGesture(TapGesture().onEnded {
                        if (NSApp.currentEvent?.clickCount ?? 1) >= 2 { if doubleClickEdits { editing = true } }
                        else { singleClick?() }
                    })
                    .help(help)
            }
        }
        .font(font)
        .italic(italic)
        .foregroundStyle(color)
        .onChange(of: editRequested) { if editRequested { editing = true } }
        .onAppear { if editRequested { editing = true } }
    }

    private func finish(save: Bool) {
        guard editing else { return }
        editing = false
        editEnded()
        let new = draft.trimmingCharacters(in: .whitespaces)
        if save && !new.isEmpty && new != name { commit(new) }
    }
}
