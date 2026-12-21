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

/// What the compression and noise gate knobs set, and while playing, the
/// level going in and how much the track's being turned down.
struct DynamicsDetails: View {
    @ObservedObject var controller: SessionController
    @ObservedObject var document: SessionDocument
    let ti: Int

    var body: some View {
        let track = document.session.tracks[ti]
        let mix = controller.mix(track: ti)
        let d = DynamicsSettings(compression: mix.compression, gate: mix.gate)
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
            HStack(alignment: .top, spacing: 24) {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                    section("Compression", String(format: "%.0f%%", mix.compression * 100))
                    row("Threshold", d.threshold == 0 ? "0 dB (off)" : String(format: "%.1f dB", d.threshold))
                    row("Ratio", String(format: "%.1f:1", DynamicsSettings.ratio))
                    row("Head room", String(format: "%.1f dB", d.headRoom))
                    row("Attack", String(format: "%.0f ms", d.attack * 1000))
                    row("Release", String(format: "%.0f ms", d.release * 1000))
                    row("Make-up gain", String(format: "%+.1f dB", d.makeUp))
                    section("Noise gate", String(format: "%.0f%%", mix.gate * 100))
                    row("Closes below", mix.gate == 0 ? "off" : String(format: "%.0f dB", d.gateThreshold))
                    row("Expansion", mix.gate == 0 ? "1:1 (off)" : String(format: "1:%.0f", d.gateRatio))
                }
                .font(.callout)
                LiveDynamics(controller: controller, ti: ti, settings: d)
            }
            Text("Turn the Compression and Noise Gate knobs; these follow them. Apple's compressor has no ratio "
                 + "setting: its head room is set for about 1.8:1 (gentler just over the threshold, firmer near 0 dB).")
                .fixedSize(horizontal: false, vertical: true)
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 470)
    }

    @ViewBuilder func section(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).font(.callout.weight(.semibold))
            Text(value).monospacedDigit().font(.callout.weight(.semibold))
        }
        .padding(.top, 4)
    }

    @ViewBuilder func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary).padding(.leading, 10)
            Text(value).monospacedDigit()
        }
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
                if levels == nil {
                    Text(controller.isPlaying ? "Off (both knobs at 0)" : "Play to see the levels")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(width: 190)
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
                Text("Turned down by").font(.caption)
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
