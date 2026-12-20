import JamSessionCore
import SwiftUI

/// The selected track's settings, opened below it across the timeline: in
/// the whole session, or with a song selected, in that song (a song follows
/// the session's setting until it's changed there; the session's setting
/// shows as a tick on each knob's arc, and ↺ goes back to it). The advanced
/// EQ is edited in a pop-up.
struct TrackEditor: View {
    @ObservedObject var controller: SessionController
    @ObservedObject var document: SessionDocument
    let ti: Int

    var track: Session.Track { document.session.tracks[ti] }

    var body: some View {
        HStack(spacing: 0) {
            // Under the track's header, part of it: selected, as it is.
            Color.clear
                .modifier(SelectedHeaderStyle(selected: true))
                .background(Color(nsColor: .windowBackgroundColor))
                .frame(width: TrackHeaders.width)
                .overlay(alignment: .trailing) { line(vertical: true) }
                .overlay(alignment: .bottom) { line() }
            HStack(alignment: .top, spacing: 14) {
                if !controller.hasAudio(track: ti) {
                    Text("No audio in this song: nothing to set.")
                        .foregroundStyle(.secondary).padding(.top, 20)
                } else {
                    eqGroup
                    knobGroup {
                        knob("Compression", \.compression, 0...1, help: "None to heavy, with make-up gain",
                             activity: { controller.dynamicsActivity(ti).compressing },
                             activityHelp: "Lit while the compressor is turning the track down")
                        knob("Noise Gate", \.gate, 0...1,
                             help: "Silences the track when it's quiet (hum, bleed from other instruments): "
                                 + "more closes it at louder levels, up to -30 dB",
                             activity: { controller.dynamicsActivity(ti).gating },
                             activityHelp: "Lit while the gate is closed, silencing the track")
                    }
                    knobGroup {
                        knob("Ambience", \.ambience, 0...1, help: "How much goes to the master's ambience room")
                        knob("Reverb", \.reverb, 0...1, help: "How much goes to the master's reverb room")
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
            .padding(.leading, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor))
            .background(songTint)
            .overlay(alignment: .top) { line() }
            .overlay(alignment: .bottom) { line() }
        }
        .frame(height: TimelineNSView.editorHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A separator (Divider would follow the HStack's direction).
    func line(vertical: Bool = false) -> some View {
        Rectangle().fill(Color(nsColor: .separatorColor))
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }

    /// A wash of the selected song's colour.
    var songTint: Color {
        guard let si = controller.editingSongIndex else { return .clear }
        return Color(nsColor: TimelineNSView.songColor(si, document.session.songs[si])).opacity(0.12)
    }

    // MARK: EQ

    /// "EQ" and the 8-band switch, at the left of its three knobs, or with
    /// the advanced EQ on, of Edit (its pop-up).
    var eqGroup: some View {
        GroupBox {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("EQ").font(.headline)
                    advancedToggle
                }
                if track.mix.advancedEQ {
                    Button { controller.advancedEQOpen = true } label: { MiniEQ(bands: track.mix.bands) }
                        .buttonStyle(.plain)
                        .popover(isPresented: $controller.advancedEQOpen, arrowEdge: .bottom) { advancedEditor }
                        .help("The 8-band EQ, the same in every song: click to shape it")
                } else {
                    HStack(alignment: .top, spacing: 6) {
                        knob("120 Hz", \.lowDB, -12...12, centered: true, help: "Low: a shelf at 120 Hz")
                        knob("1 kHz", \.midDB, -12...12, centered: true, help: "Mid: a bell at 1 kHz")
                        knob("6 kHz", \.highDB, -12...12, centered: true, help: "High: a shelf at 6 kHz")
                    }
                }
            }
            .padding(4)
        }
        .fixedSize()
    }

    var advancedToggle: some View {
        VStack(alignment: .leading, spacing: 2) {
        Text("8-band").font(.caption)
        Toggle("8-band", isOn: Binding(get: { track.mix.advancedEQ },
                                         set: { v in
                                             controller.setAdvancedEQ(track: ti, v)
                                             if v { controller.advancedEQOpen = true }   // straight into its editor
                                         }))
            .toggleStyle(.switch).controlSize(.mini).labelsHidden()
        }
            .help("An eight-band EQ you shape on a graph over the track's spectrum, instead of the three "
                  + "knobs. It applies to the whole track, in every song (the knobs' song settings don't apply while it's on).")
    }

    /// The advanced EQ's pop-up: closed by its ✕, Esc, or clicking away.
    var advancedEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("8-band EQ: \(track.name)").font(.headline)
                Text("applies to the whole track").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Flat") { controller.resetEQBands(track: ti) }
                    .controlSize(.small)
                    .disabled(track.mix.bands == ParametricEQ.defaults)
                    .help("Back to the eight bands, flat")
                Button { controller.advancedEQOpen = false } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 14)).foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .keyboardShortcut(.cancelAction)
                .help("Close (Esc)")
            }
            .frame(width: AdvancedEQView.size.width)
            AdvancedEQView(controller: controller, document: document, ti: ti)
        }
        .padding(14)
    }

    // MARK: knobs

    func knobGroup<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        GroupBox {
            HStack(alignment: .top, spacing: 6, content: content).padding(4)
        }
        .fixedSize()
    }

    /// A knob for one of the track's settings (with a song selected, the song's).
    /// 0...1 settings show as a percentage, others in dB.
    func knob(_ label: String, _ key: WritableKeyPath<TrackMix, Float>,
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
            marker: inSong ? track.mix[keyPath: key] : nil,
            overridden: controller.overrides(track: ti, key),
            actionName: "Change \(track.name) \(label)",
            format: format,
            reset: { controller.resetValue(track: ti, key) },
            activity: activity, activityHelp: activityHelp)
            .help(help + ". Drag up or down to turn (Option: finely); double-click "
                  + (inSong ? "for the session's setting" : "to reset"))
    }
}
