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
                    // A stereo pair: one header across both its tracks.
                    let lower = document.session.partner(i).flatMap { $0 == i + 1 ? $0 : nil }
                    if document.session.partner(i) != i - 1 || i == 0 {
                        TrackHeader(controller: controller, track: track, index: i, lower: lower,
                                    mix: controller.mix(track: i))
                            .frame(height: TimelineNSView.trackHeight * (lower == nil ? 1 : 2))
                    }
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

/// Beside the song lane: the Song override checkbox, and under it, when
/// it's on and a song is active, the song whose own settings the track
/// headers and editor are showing and changing.
struct SongLaneHeader: View {
    @ObservedObject var controller: SessionController

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle("Song override", isOn: $controller.overrideSongs)
                .toggleStyle(.checkbox)
                .font(.callout)
                .help("Edit this song's mix, not the session's")
            HStack(spacing: 4) {
                if let si = controller.editingSongIndex {
                    let song = controller.session.songs[si]
                    Text(song.name).italic(song.nameGuessed).lineLimit(1)
                        .padding(.horizontal, 7).padding(.vertical, 1)
                        .foregroundStyle(.black.opacity(0.85))
                        .background(Capsule().fill(Color(nsColor: TimelineNSView.songColor(si, song))))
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

struct TrackHeader: View {
    @ObservedObject var controller: SessionController
    let track: Session.Track
    let index: Int
    /// A stereo pair's lower half (this is its upper): one header for both.
    var lower: Int? = nil
    let mix: TrackMix
    @State private var dragging = false        // the level slider
    @State private var resetLevel = false      // it was double-clicked
    @State private var dropTarget = false

    static let knobSize: CGFloat = 28
    var selected: Bool { controller.isSelected(track: track.id) }
    var indices: [Int] { [index] + (lower.map { [$0] } ?? []) }
    /// "keys L + keys R", or for a pair whose halves share a name, it once.
    var name: String {
        guard let lower else { return track.name }
        let other = controller.session.tracks[lower].name
        return other == track.name ? track.name : "\(track.name) + \(other)"
    }
    var hasAudio: Bool { indices.contains { controller.hasAudio(track: $0) } }

    // The level slider: a stereo pair's sets both halves' own levels (see SessionController.pairLevel).
    var level: Float { lower.map { controller.pairLevel(index, $0).level } ?? mix.gainDB }
    var sessionLevel: Float { lower.map { controller.pairLevel(index, $0, sessions: true).level } ?? track.mix.gainDB }
    var levelOverridden: Bool {
        lower.map { controller.overridesPairLevel(index, $0) } ?? controller.overrides(track: index, \.gainDB)
    }
    func setLevel(_ v: Float) {
        if let lower { controller.setPairLevel(index, lower, level: v) } else { controller.setValue(track: index, \.gainDB, v) }
    }
    func resetLevelValue() {
        if let lower { controller.resetPairLevel(index, lower) } else { controller.resetValue(track: index, \.gainDB) }
    }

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
                .help("Instrument")
                EditableName(name: name, font: .callout.weight(.medium),
                             help: "Double-click to rename",
                             singleClick: { controller.toggleTrack(track.id) }) { controller.renameTrack(index, to: $0) }
            }
            if !hasAudio {
                Text("No audio in this song").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help("Silent in this song")
            } else {
            HStack(spacing: 4) {
                Toggle("M", isOn: Binding(get: { mix.mute }, set: { controller.setMute(track: index, $0) }))
                    .toggleStyle(.button).controlSize(.mini)
                    .help("Mute")
                Toggle("S", isOn: Binding(get: { controller.soloed.contains(track.id) },
                                          set: { _ in controller.toggleSolo(track.id) }))
                    .toggleStyle(.button).controlSize(.mini)
                    .help("Solo")
                Slider(value: Binding(get: { level }, set: { setLevel($0) }),
                       in: -36...12) { editing in
                    dragging = editing
                    if editing {
                        // A double-click: back to the session's level (in a song) or 0 dB.
                        resetLevel = (NSApp.currentEvent?.clickCount ?? 1) >= 2
                        controller.beginContinuousEdit()
                    } else {
                        controller.endContinuousEdit("Change \(name) Level")
                        if resetLevel { resetLevelValue(); resetLevel = false }
                    }
                }
                .controlSize(.mini)
                .tint(levelOverridden ? .orange : nil)
                .overlay(alignment: .bottomLeading) {   // overriding a song: a tick at the session's level
                    if controller.songEditing { SliderTick(fraction: CGFloat((sessionLevel + 36) / 48)) }
                }
                .help(String(format: "Level %+.1f dB", level))
                .overlay(alignment: .topTrailing) {
                    if dragging {
                        Text(String(format: "%+.1f dB", level))
                            .font(.caption2.monospacedDigit().weight(.medium))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(.regularMaterial, in: Capsule())
                            .offset(y: -16)
                            .fixedSize()
                    }
                }
                if let lower {   // a stereo pair: its balance (all the way to one side silences the other half)
                    let b = controller.pairLevel(index, lower).balance
                    Knob(controller: controller,
                         value: Binding(get: { controller.pairLevel(index, lower).balance },
                                        set: { controller.setPairLevel(index, lower, balance: $0) }),
                         range: -1...1, centered: true,
                         tint: controller.overridesPairBalance(index, lower) ? .orange : .accentColor,
                         marker: controller.songEditing ? controller.pairLevel(index, lower, sessions: true).balance : nil,
                         size: Self.knobSize, actionName: "Change \(name) Balance", format: Knob.panText,
                         reset: { controller.resetPairBalance(index, lower) })
                        .frame(height: 20)   // the arc can reach over the rows above and below
                        .help("Balance " + Knob.panText(b))
                } else if let p = controller.session.partner(index) {   // a pair's half on its own: panned hard
                    HStack(spacing: 1) {
                        Image(systemName: "link")
                        Text(p > index ? "L" : "R").fontWeight(.semibold)
                    }
                    .font(.caption2).foregroundStyle(.secondary)
                    .frame(width: Self.knobSize, height: 20)
                    .help("Stereo pair with \(controller.session.tracks[p].name)")
                } else {
                    let overridden = controller.overrides(track: index, \.pan)
                    Knob(controller: controller,
                         value: Binding(get: { mix.pan }, set: { controller.setValue(track: index, \.pan, $0) }),
                         range: -1...1, centered: true, tint: overridden ? .orange : .accentColor,
                         marker: controller.songEditing ? track.mix.pan : nil,
                         size: Self.knobSize, actionName: "Change \(track.name) Pan", format: Knob.panText,
                         reset: { controller.resetValue(track: index, \.pan) })
                        .frame(height: 20)   // the arc can reach over the rows above and below
                        .help("Pan " + Knob.panText(mix.pan))
                }
            }
            ForEach(indices, id: \.self) { MeterBar(controller: controller, track: $0) }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(maxHeight: .infinity)
        .modifier(SelectedHeaderStyle(selected: selected))
        .overlay(alignment: .bottom) {   // none above the track editor: one with it
            if controller.editorAfterIndex != indices.last { Divider() }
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
        .opacity(mix.mute || !hasAudio ? 0.55 : 1)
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
            controller.moveTrack(id, to: from < index ? indices.last! + 1 : index)   // takes this track's (or pair's) place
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

/// A tick under a small slider at a value (as a fraction of its range): the session's level.
struct SliderTick: View {
    let fraction: CGFloat
    var body: some View {
        GeometryReader { g in
            let inset: CGFloat = 6
            let x = inset + max(0, min(1, fraction)) * (g.size.width - 2 * inset)
            Capsule().fill(Color.primary.opacity(0.8))
                .frame(width: 1.5, height: 5)
                .offset(x: x - 0.75, y: g.size.height - 1)
        }
        .allowsHitTesting(false)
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
