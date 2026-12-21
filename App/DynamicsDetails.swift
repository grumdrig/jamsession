import AppKit
import JamSessionCore
import SwiftUI

/// A pop-up that stays open while the rest of the window is used (turning a
/// knob doesn't close it, as it would a SwiftUI popover); closed by setting
/// `isPresented` false. Put it in a background of the view it points at.
struct PersistentPopover<Content: View>: NSViewRepresentable {
    @Binding var isPresented: Bool
    var edge: NSRectEdge = .minY
    @ViewBuilder let content: () -> Content

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let c = context.coordinator
        c.onClose = { isPresented = false }
        if isPresented {
            if let p = c.popover {
                (p.contentViewController as? NSHostingController<Content>)?.rootView = content()
            } else {
                let p = NSPopover()
                p.behavior = .applicationDefined
                p.animates = false
                let host = NSHostingController(rootView: content())
                host.sizingOptions = .preferredContentSize
                p.contentViewController = host
                p.delegate = c
                c.popover = p
                DispatchQueue.main.async {   // once the view's in its window
                    guard view.window != nil, c.popover === p else { return }
                    p.show(relativeTo: view.bounds, of: view, preferredEdge: edge)
                }
            }
        } else if let p = c.popover {
            c.popover = nil
            p.close()
        }
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        coordinator.popover?.close()
        coordinator.popover = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, NSPopoverDelegate {
        var popover: NSPopover?
        var onClose: () -> Void = {}
        func popoverDidClose(_ notification: Notification) {
            if popover != nil { popover = nil; onClose() }
        }
    }
}

/// The compressor's and noise gate's settings, each with a small slider, and
/// while playing, the level going in and the attenuation. The Threshold slider
/// moves the Compression knob but leaves the make-up gain (turning the knob
/// sets both); Closes Below moves the Noise Gate knob.
struct DynamicsDetails: View {
    @ObservedObject var controller: SessionController
    @ObservedObject var document: SessionDocument
    let ti: Int

    var body: some View {
        let track = document.session.tracks[ti]
        let mix = controller.mix(track: ti)
        let d = DynamicsSettings(mix)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Dynamics: \(track.name)").font(.headline)
                if let si = controller.editingSongIndex {
                    let song = document.session.songs[si]
                    Text("in").foregroundStyle(.secondary)
                    Text(song.name).lineLimit(1)
                        .padding(.horizontal, 8).padding(.vertical, 1)
                        .foregroundStyle(.black.opacity(0.85))
                        .background(Capsule().fill(Color(nsColor: TimelineNSView.songColor(si, song))))
                }
                Spacer()
                Button { controller.dynamicsDetailsOpen = false } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 14)).foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Close (Esc)")
            }
            HStack(alignment: .top, spacing: 20) {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 3) {
                    section("Compression", String(format: "%.0f%%", mix.compression * 100))
                    row("Threshold", d.threshold, -40...0, String(format: "%.1f dB", d.threshold), "Change Threshold",
                        help: "Moves the Compression knob, leaving the make-up gain") {
                        controller.setValue(track: ti, \.compression, DynamicsSettings.compression(for: $0))
                    }
                    row("Ratio", mix.ratio, DynamicsSettings.ratioRange, String(format: "%.1f:1", mix.ratio),
                        "Change Ratio", log: true,
                        help: "Apple's compressor has no ratio: its head room (\(String(format: "%.1f dB", d.headRoom))) "
                            + "is set for this on average, gentler just over the threshold and firmer near 0 dB") {
                        controller.setValue(track: ti, \.ratio, $0)
                    }
                    row("Attack", mix.attackMS, 1...200, String(format: "%.0f ms", mix.attackMS), "Change Attack", log: true) {
                        controller.setValue(track: ti, \.attackMS, $0)
                    }
                    row("Release", mix.releaseMS, 20...1000, String(format: "%.0f ms", mix.releaseMS), "Change Release",
                        log: true) {
                        controller.setValue(track: ti, \.releaseMS, $0)
                    }
                    row("Make-up gain", mix.makeUpDB, 0...12, String(format: "%+.1f dB", mix.makeUpDB), "Change Make-Up Gain",
                        help: "Turning the Compression knob sets this to go with its threshold") {
                        controller.setValue(track: ti, \.makeUpDB, $0)
                    }
                    section("Noise gate", String(format: "%.0f%%", mix.gate * 100))
                    row("Closes below", d.gateThreshold, -60...(-30),
                        mix.gate == 0 ? "off" : String(format: "%.0f dB", d.gateThreshold), "Change Noise Gate",
                        help: "Moves the Noise Gate knob (all the way down: off)") {
                        controller.setValue(track: ti, \.gate, DynamicsSettings.gate(for: $0))
                    }
                    GridRow {
                        Text("Expansion").foregroundStyle(.secondary).padding(.leading, 10)
                        Text("follows the knob").font(.caption).foregroundStyle(.tertiary)
                        Text(mix.gate == 0 ? "1:1" : String(format: "1:%.0f", d.gateRatio)).monospacedDigit()
                    }
                }
                .font(.callout)
                LiveDynamics(controller: controller, ti: ti, settings: d)
            }
        }
        .padding(14)
        .frame(width: 560)
    }

    @ViewBuilder func section(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).font(.callout.weight(.semibold))
            Color.clear.frame(width: 1, height: 1)
            Text(value).monospacedDigit().font(.callout.weight(.semibold))
        }
        .padding(.top, 4)
    }

    /// A setting with a small slider (on a log scale for times and the ratio);
    /// a drag is one undo step.
    func row(_ label: String, _ value: Float, _ range: ClosedRange<Float>, _ text: String, _ action: String,
             log: Bool = false, help: String = "", set: @escaping (Float) -> Void) -> some View {
        let to: (Float) -> Double = { log ? Double(logf($0)) : Double($0) }
        let from: (Double) -> Float = { log ? expf(Float($0)) : Float($0) }
        return GridRow {
            Text(label).foregroundStyle(.secondary).padding(.leading, 10)
            Slider(value: Binding(get: { to(max(range.lowerBound, min(range.upperBound, value))) },
                                  set: { set(from($0)) }),
                   in: to(range.lowerBound)...to(range.upperBound)) { editing in
                if editing { controller.beginContinuousEdit() } else { controller.endContinuousEdit(action) }
            }
            .controlSize(.mini)
            .frame(width: 120)
            Text(text).monospacedDigit()
        }
        .help(help)
    }
}

/// The level going into the dynamics unit (with the compressor's threshold
/// and the gate's marked on it) and the gain reduction, while playing.
struct LiveDynamics: View {
    @ObservedObject var controller: SessionController
    let ti: Int
    let settings: DynamicsSettings
    static let floor: Float = -72

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !controller.isPlaying)) { _ in
            let levels = controller.dynamicsLevels(ti)
            VStack(alignment: .leading, spacing: 10) {
                meter("In", level: levels?.input, marks: [
                    (settings.threshold, Color.orange, "compression threshold"),
                    (settings.gateRatio > 1.01 ? settings.gateThreshold : nil, Color.purple, "gate threshold"),
                ])
                reduction(levels?.reduction)
            }
            .frame(width: 170)
        }
    }

    func fraction(_ db: Float) -> CGFloat { CGFloat(max(0, min(1, (db - Self.floor) / -Self.floor))) }

    func meter(_ title: String, level: Float?, marks: [(Float?, Color, String)]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Input").font(.caption)
                Spacer()
                Text(level.map { String(format: "%.0f dB", $0) } ?? "–").font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.15))
                    if let level { Capsule().fill(Color.green).frame(width: g.size.width * fraction(level)) }
                    ForEach(Array(marks.enumerated()), id: \.offset) { _, m in
                        if let db = m.0 {
                            Rectangle().fill(m.1).frame(width: 2, height: 12)
                                .offset(x: g.size.width * fraction(db) - 1)
                                .help("The \(m.2): \(String(format: "%.0f dB", db))")
                        }
                    }
                }
            }
            .frame(height: 8)
            HStack(spacing: 10) {
                Label("compressor", systemImage: "square.fill").foregroundStyle(.orange)
                if settings.gateRatio > 1.01 { Label("gate", systemImage: "square.fill").foregroundStyle(.purple) }
            }
            .font(.caption2).labelStyle(.titleAndIcon)
        }
    }

    func reduction(_ db: Float?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Attenuation").font(.caption)
                Spacer()
                Text(db.map { String(format: "%.1f dB", $0 > 0.05 ? $0 : 0) } ?? "–").font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.15))
                    if let db { Capsule().fill(Color.orange).frame(width: g.size.width * CGFloat(max(0, min(1, db / 24)))) }
                }
            }
            .frame(height: 8)
        }
    }
}
