import JamSessionCore
import SwiftUI

/// The track headers to the left of the timeline: instrument, name, mute,
/// solo, level and a meter. They scroll up and down with the tracks but not
/// sideways. In song view, mute and level are the selected song's.
struct TrackHeaders: View {
    @ObservedObject var controller: SessionController
    @ObservedObject var document: SessionDocument
    static let width: CGFloat = 220

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: TimelineNSView.rulerHeight + TimelineNSView.songHeight)
            ForEach(document.session.tracks.indices, id: \.self) { i in
                TrackHeader(controller: controller, track: document.session.tracks[i], index: i,
                            mix: controller.mix(track: i))
                    .frame(height: TimelineNSView.trackHeight)
            }
            Spacer(minLength: 0)
        }
        .offset(y: -controller.scrollY)
        .frame(width: Self.width, alignment: .top)
        .frame(maxHeight: .infinity, alignment: .top)
        .clipped()
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct TrackHeader: View {
    @ObservedObject var controller: SessionController
    let track: Session.Track
    let index: Int
    let mix: TrackMix

    var selected: Bool { controller.selectedTrackID == track.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Menu {
                    ForEach(Session.Instrument.allCases, id: \.self) { inst in
                        Button(inst.title + (inst == track.shownInstrument ? "  ✓" : "")) {
                            controller.modify("Change Instrument") { $0.tracks[index].instrument = inst }
                        }
                    }
                    Divider()
                    Button("Guess from the Name") {
                        controller.modify("Change Instrument") { $0.tracks[index].instrument = nil }
                    }
                } label: {
                    InstrumentIcon(instrument: track.shownInstrument)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("The instrument (click to change)")
                TrackNameField(name: track.name) { controller.renameTrack(index, to: $0) }
            }
            HStack(spacing: 4) {
                Toggle("M", isOn: Binding(get: { mix.mute }, set: { controller.setMute(track: index, $0) }))
                    .toggleStyle(.button).controlSize(.mini)
                    .help(controller.songView ? "Mute in this song" : "Mute")
                Toggle("S", isOn: Binding(get: { controller.soloed.contains(track.id) },
                                          set: { _ in controller.toggleSolo(track.id) }))
                    .toggleStyle(.button).controlSize(.mini)
                    .help("Solo (while listening; not saved)")
                Slider(value: Binding(get: { mix.gainDB }, set: { controller.setValue(track: index, \.gainDB, $0) }),
                       in: -36...12) { editing in
                    if editing { controller.beginContinuousEdit() }
                    else { controller.endContinuousEdit("Change \(track.name) Level") }
                }
                .controlSize(.mini)
                .help(controller.songView ? "Level in this song" : "Level")
                Text(String(format: "%+.1f", mix.gainDB))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(controller.overrides(track: index, \.gainDB) ? Color.accentColor : .secondary)
                    .frame(width: 32, alignment: .trailing)
                    .onTapGesture(count: 2) { controller.resetValue(track: index, \.gainDB) }
            }
            MeterBar(controller: controller, track: index)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(maxHeight: .infinity)
        .background(selected ? Color.accentColor.opacity(0.16) : Color.clear)
        .overlay(alignment: .bottom) { Divider() }
        .overlay(alignment: .trailing) { Divider() }
        .contentShape(Rectangle())
        .onTapGesture { controller.selectTrack(track.id) }
        .opacity(mix.mute ? 0.6 : 1)
    }
}

/// A track's name, edited in place; committed on Return or clicking away.
struct TrackNameField: View {
    let name: String
    let commit: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name", text: $draft)
            .textFieldStyle(.plain)
            .font(.callout.weight(.medium))
            .lineLimit(1)
            .focused($focused)
            .onAppear { draft = name }
            .onChange(of: name) { if !focused { draft = name } }
            .onChange(of: focused) { if !focused && draft != name { commit(draft) } }
            .onSubmit { if draft != name { commit(draft) } }
    }
}
