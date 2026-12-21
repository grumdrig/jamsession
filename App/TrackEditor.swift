import JamSessionCore
import SwiftUI

/// The selected track's settings, opened below it across the timeline: in
/// the whole session, or with a song selected, in that song (a song follows
/// the session's setting until it's changed there; the session's setting
/// shows as a tick on each knob's arc, and the revert icon goes back to it). The advanced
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
                    HStack(alignment: .top, spacing: 14) {
                    eqGroup
                    knobGroup("Dyn", side: { dynamicsDetailsButton }) {
                        knob("Compression", \.compression, 0...1,
                             help: "Threshold (red: attenuation)",
                             set: { controller.setCompression(track: ti, $0) },
                             reset: { controller.resetCompression(track: ti) },
                             meter: { compressorAttenuation / 20 },
                             format: { $0 <= 0 ? "Off" : dB(DynamicsSettings.threshold(for: $0)) })
                        knob("Noise Gate", \.gate, 0...1,
                             help: "Closes below (yellow: closed)",
                             flash: { controller.dynamicsActivity(ti).gating },
                             format: { $0 <= 0 ? "Off" : dB(DynamicsSettings.gateThreshold(for: $0)) })
                    }
                    knobGroup("Sends") {
                        knob("Ambience", \.ambience, 0...1, help: "Ambience send",
                             format: sendText)
                        knob("Reverb", \.reverb, 0...1, help: "Reverb send",
                             format: sendText)
                    }
                    }
                    // The details pop up below the knobs (or above, without room), not over them.
                    .background(PersistentPopover(isPresented: $controller.advancedEQOpen) { advancedEditor })
                    .background(PersistentPopover(isPresented: $controller.dynamicsDetailsOpen) {
                        DynamicsDetails(controller: controller, document: document, ti: ti)
                    })
                    // Opaque: the song's edges go behind the knobs, not through them.
                    .background(Color(nsColor: .windowBackgroundColor))
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
            .padding(.leading, leading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                // Overriding a song: its edges carry on across this row, behind the knobs.
                ZStack(alignment: .topLeading) {
                    Color(nsColor: .windowBackgroundColor)
                    if let s = controller.editingSongXs, let color = controller.songOutline {
                        ForEach([s.left, s.right], id: \.self) { x in
                            color.frame(width: 2).offset(x: x - 1)
                        }
                    }
                }
                .clipped()
            }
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

    /// The knobs' width, measured, for lining them up with the song.
    @State private var contentWidth: CGFloat = 0

    /// Where the knobs start: overriding a song, as near its left edge as
    /// they can while still fitting in view.
    var leading: CGFloat {
        let pad: CGFloat = 14
        guard let s = controller.editingSongXs, contentWidth > 0 else { return pad }
        return max(pad, min(s.left + pad, controller.timelineSpan.width - contentWidth - pad))
    }

    /// The mix being shown: overriding a song, the song's.
    var mix: TrackMix { controller.mix(track: ti) }
    /// Overriding a song with its own EQ: the session's, for comparison.
    var sessionBands: [EQBand]? { controller.songEditing && mix.bands != track.mix.bands ? track.mix.bands : nil }

    /// The EQ's three knobs (the gains of its 3rd, 5th and 7th bands), and
    /// its details (the eight bands' pop-up).
    var eqGroup: some View {
        let b = mix.bands
        func eqKnob(_ key: WritableKeyPath<TrackMix, Float>, _ k: Int) -> some View {
            let band = b[k]
            return knob(frequencyText(band.frequency), key, -12...12, centered: true,
                        help: "\(band.kind.title) gain")
        }
        return knobGroup("EQ", side: {
            if controller.overridesEQ(track: ti) {
                Button { controller.resetSongEQ(track: ti) } label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(.borderless).controlSize(.mini)
                    .help("Revert to session")
            }
            eqDetailsButton
        }) {
            eqKnob(\.lowDB, 2)
            eqKnob(\.midDB, 4)
            eqKnob(\.highDB, 6)
        }
    }

    func frequencyText(_ f: Float) -> String {
        // Up to three significant figures, without trailing zeros: 100 Hz, 1.16 kHz, 7 kHz.
        f >= 1000 ? String(format: "%g kHz", (f / 10).rounded() / 100) : String(format: "%.0f Hz", f)
    }

    /// Under the EQ's title: the eight bands, in a pop-up (below the knobs) that stays open while knobs turn.
    var eqDetailsButton: some View {
        Button {
            controller.advancedEQOpen.toggle()
            if controller.advancedEQOpen { controller.dynamicsDetailsOpen = false }
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 11))
                .foregroundStyle(controller.advancedEQOpen ? Color.accentColor : .secondary)
        }
        .buttonStyle(.borderless)
        .help("EQ details")
    }

    /// The 8-band EQ's pop-up: closed by its ✕, Esc, or clicking away.
    var advancedEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("EQ: \(track.name)").font(.headline)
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
                    Button { controller.resetSongEQ(track: ti) } label: { Image(systemName: "arrow.uturn.backward") }
                        .controlSize(.small)
                        .help("Revert to session")
                }
                Button("Flat") { controller.resetEQBands(track: ti) }
                    .controlSize(.small)
                    .disabled(mix.bands == ParametricEQ.defaults)
                    .help("Flatten")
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

    /// Under the dynamics knobs' title: their details (the dynamics unit's
    /// settings and levels), in a pop-up that stays open while knobs turn.
    var dynamicsDetailsButton: some View {
        Button {
            controller.dynamicsDetailsOpen.toggle()
            if controller.dynamicsDetailsOpen { controller.advancedEQOpen = false }
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 11))
                .foregroundStyle(controller.dynamicsDetailsOpen ? Color.accentColor : .secondary)
        }
        .buttonStyle(.borderless)
        .help("Dynamics details")
    }

    // MARK: knobs

    /// A send's level (0...1, as a gain): Off, or in dB.
    func sendText(_ v: Float) -> String { v <= 0 ? "Off" : dB(20 * log10(v)) }

    /// A whole-dB level, with a real minus sign.
    func dB(_ v: Float) -> String {
        let r = v.rounded()
        return String(format: "%.0f dB", r == 0 ? 0 : r).replacingOccurrences(of: "-", with: "−")
    }

    /// A group of knobs, its title turned on its side at the left (top), and
    /// its buttons (details, back to the session's) under it (bottom).
    func knobGroup<Side: View, Content: View>(_ title: String, @ViewBuilder side: () -> Side = { EmptyView() },
                                              @ViewBuilder _ content: () -> Content) -> some View {
        GroupBox {
            HStack(alignment: .top, spacing: 8) {
                VStack(spacing: 4) {
                    Sideways { Text(title).font(.headline).fixedSize().rotationEffect(.degrees(-90)) }
                    Spacer(minLength: 0)
                    side()
                }
                .frame(width: 16)
                HStack(alignment: .top, spacing: 6, content: content)
            }
            .padding(4)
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
            .help(help)
    }
}

/// Its content turned on its side (rotated a quarter turn), taking up the
/// turned size, so it lays out as it looks.
struct Sideways: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let v = subviews.first else { return .zero }
        let s = v.sizeThatFits(.unspecified)
        return CGSize(width: s.height, height: s.width)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: .unspecified)
    }
}
