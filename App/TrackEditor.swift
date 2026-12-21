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
                        knob("Compression", \.compression, 0...1,
                             help: "None to heavy, shown as its threshold: down to −40 dB, with make-up gain to match. "
                                 + "While playing, red over its arc: how far the track's being turned down (to 20 dB)",
                             set: { controller.setCompression(track: ti, $0) },
                             reset: { controller.resetCompression(track: ti) },
                             meter: { compressorAttenuation / 20 },
                             format: { $0 <= 0 ? "Off" : dB(DynamicsSettings.threshold(for: $0)) })
                            .overlay(alignment: .bottomTrailing) { dynamicsDetailsButton }
                        knob("Noise Gate", \.gate, 0...1,
                             help: "Silences the track when it's quiet (hum, bleed from other instruments): "
                                 + "shown as the level it closes below, up to −30 dB. While playing, its arc lights "
                                 + "yellow while it's closed",
                             flash: { controller.dynamicsActivity(ti).gating },
                             format: { $0 <= 0 ? "Off" : dB(DynamicsSettings.gateThreshold(for: $0)) })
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


    // MARK: EQ

    /// The mix being shown: overriding a song, the song's.
    var mix: TrackMix { controller.mix(track: ti) }
    /// Overriding a song with its own 8-band bands: the session's, for comparison.
    var sessionBands: [EQBand]? { controller.songEditing && mix.bands != track.mix.bands ? track.mix.bands : nil }

    /// "EQ" and the 8-band switch, at the left of its three knobs, or with
    /// the 8-band EQ on, of a small picture of it (click: its pop-up).
    var eqGroup: some View {
        GroupBox {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("EQ").font(.headline)
                    advancedToggle
                }
                if mix.advancedEQ {
                    Button { controller.advancedEQOpen = true } label: {
                        MiniEQ(bands: mix.bands, sessionBands: sessionBands)
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $controller.advancedEQOpen, arrowEdge: .bottom) { advancedEditor }
                    .help(controller.songEditing ? "The 8-band EQ in this song (dashed: the session's): click to shape it"
                          : "The 8-band EQ: click to shape it")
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
        let overridden = controller.overridesEQ(track: ti)
        return VStack(alignment: .leading, spacing: 2) {
            Text("8-band").font(.caption)
                .padding(.horizontal, overridden ? 3 : 0)
                .background(overridden ? Color.orange.opacity(0.35) : .clear, in: RoundedRectangle(cornerRadius: 3))
            Toggle("8-band", isOn: Binding(get: { mix.advancedEQ },
                                           set: { v in
                                               controller.setAdvancedEQ(track: ti, v)
                                               if v { controller.advancedEQOpen = true }   // straight into its editor
                                           }))
                .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                .tint(overridden ? .orange : nil)
            if overridden {
                Button("↺ Session's") { controller.resetSongEQ(track: ti) }
                    .buttonStyle(.borderless).controlSize(.mini)
                    .help("Back to the session's 8-band EQ (on or off, and its bands) in this song")
            }
        }
        .help("An eight-band EQ you shape on a graph over the track's spectrum, instead of the three knobs"
              + (controller.songEditing ? ". In this song (orange: it differs from the session's; the song "
                 + "keeps its three knob settings for when it's off)." : "."))
    }

    /// The 8-band EQ's pop-up: closed by its ✕, Esc, or clicking away.
    var advancedEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("8-band EQ: \(track.name)").font(.headline)
                if let si = controller.editingSongIndex {
                    let song = document.session.songs[si]
                    Text("in").foregroundStyle(.secondary)
                    Text(song.name).lineLimit(1)
                        .padding(.horizontal, 8).padding(.vertical, 1)
                        .foregroundStyle(.black.opacity(0.85))
                        .background(Capsule().fill(Color(nsColor: TimelineNSView.songColor(si, song))))
                    if sessionBands != nil {
                        Text("dashed: the session's").font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("the whole session").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if controller.overridesEQ(track: ti) {
                    Button("Session's") { controller.resetSongEQ(track: ti) }
                        .controlSize(.small)
                        .help("Back to the session's 8-band EQ in this song")
                }
                Button("Flat") { controller.resetEQBands(track: ti) }
                    .controlSize(.small)
                    .disabled(mix.bands == ParametricEQ.defaults)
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

    /// How far the compressor's turning the track down now (dB): what the
    /// dynamics unit reports, unless that's the gate, closed.
    var compressorAttenuation: Float {
        guard let l = controller.dynamicsLevels(ti) else { return 0 }
        let m = controller.mix(track: ti)
        if m.gate > 0 && l.input < DynamicsSettings.gateThreshold(for: m.gate) { return 0 }
        return max(0, l.reduction)
    }

    /// In the Compression knob's corner: its details (the dynamics unit's
    /// settings and levels), in a pop-up that stays open while knobs turn.
    var dynamicsDetailsButton: some View {
        Button { controller.dynamicsDetailsOpen.toggle() } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 11))
                .foregroundStyle(controller.dynamicsDetailsOpen ? Color.accentColor : .secondary)
        }
        .buttonStyle(.borderless)
        .help("Details: the compressor and noise gate's settings, and their levels while playing")
        .background(PersistentPopover(isPresented: $controller.dynamicsDetailsOpen) {
            DynamicsDetails(controller: controller, document: document, ti: ti)
        })
    }

    // MARK: knobs

    /// A whole-dB level, with a real minus sign.
    func dB(_ v: Float) -> String { String(format: "%.0f dB", v).replacingOccurrences(of: "-", with: "−") }

    func knobGroup<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        GroupBox {
            HStack(alignment: .top, spacing: 6, content: content).padding(4)
        }
        .fixedSize()
    }

    /// A knob for one of the track's settings (with a song selected, the song's).
    /// 0...1 settings show as a percentage, others in dB, unless `format` says.
    func knob(_ label: String, _ key: WritableKeyPath<TrackMix, Float>,
              _ range: ClosedRange<Float>, centered: Bool = false, help: String,
              set: ((Float) -> Void)? = nil, reset: (() -> Void)? = nil,
              meter: (() -> Float?)? = nil, flash: (() -> Bool)? = nil,
              format: ((Float) -> String)? = nil) -> some View {
        let inSong = controller.editingSongIndex != nil
        let format: (Float) -> String = format ?? (range == 0...1 ? { String(format: "%.0f%%", $0 * 100) }
                                                                 : { String(format: "%+.1f dB", $0) })
        return LabeledKnob(
            controller: controller, label: label,
            value: Binding(get: { controller.mix(track: ti)[keyPath: key] },
                           set: { v in if let set { set(v) } else { controller.setValue(track: ti, key, v) } }),
            range: range, centered: centered,
            marker: inSong ? track.mix[keyPath: key] : nil,
            overridden: controller.overrides(track: ti, key),
            actionName: "Change \(track.name) \(label)",
            format: format,
            reset: reset ?? { controller.resetValue(track: ti, key) },
            meter: meter, flash: flash)
            .help(help + ". Drag up or down to turn (Option: finely); double-click "
                  + (inSong ? "for the session's setting" : "to reset"))
    }
}
