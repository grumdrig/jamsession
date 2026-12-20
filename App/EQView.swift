import JamSessionCore
import SwiftUI

/// The advanced EQ: its curve over the track's live spectrum (grey before the
/// EQ, coloured after it, while playing), a point for each band to drag
/// (across for frequency, up and down for gain), and the selected band's
/// settings below. A stereo pair shares one EQ.
struct AdvancedEQView: View {
    @ObservedObject var controller: SessionController
    @ObservedObject var document: SessionDocument   // so the band's settings below show its changes
    let ti: Int
    @State private var selected: Int?
    @State private var dragging: Int?
    @State private var spectrum: Spectrum?

    static let size = CGSize(width: 560, height: 170)
    static let colors: [Color] = [.gray, .orange, .yellow, .green, .mint, .cyan, .blue, .purple]

    var track: Session.Track { document.session.tracks[ti] }
    var bands: [EQBand] { track.mix.bands }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            graph
            editor
        }
        .onChange(of: track.id) { selected = nil }
        .onAppear {   // for testing: -testEQBand <n> selects a band
            let n = UserDefaults.standard.integer(forKey: "testEQBand")
            if n > 0 { selected = n - 1 }
        }
        .task(id: track.id) {
            // The spectrum while this is shown (the player may come later).
            let id = track.id
            while !Task.isCancelled {
                if spectrum == nil { spectrum = controller.startSpectrum(track: id) }
                try? await Task.sleep(for: .seconds(1))
            }
            controller.stopSpectrum(track: id)
            spectrum = nil
        }
    }

    // MARK: Scales

    static let dbRange: ClosedRange<Double> = -18...18
    static let spectrumRange: ClosedRange<Double> = -90...0

    static func x(_ f: Double, _ w: CGFloat) -> CGFloat { CGFloat(log10(f / 20) / 3) * w }
    static func frequency(_ x: CGFloat, _ w: CGFloat) -> Double { 20 * pow(1000, Double(max(0, min(w, x)) / w)) }
    static func y(_ db: Double, _ h: CGFloat) -> CGFloat {
        CGFloat((dbRange.upperBound - max(dbRange.lowerBound, min(dbRange.upperBound, db))) / (dbRange.upperBound - dbRange.lowerBound)) * h
    }
    static func gain(_ y: CGFloat, _ h: CGFloat) -> Double {
        dbRange.upperBound - Double(max(0, min(h, y)) / h) * (dbRange.upperBound - dbRange.lowerBound)
    }
    static func spectrumY(_ db: Float, _ h: CGFloat) -> CGFloat {
        let r = spectrumRange
        return CGFloat((r.upperBound - max(r.lowerBound, min(r.upperBound, Double(db)))) / (r.upperBound - r.lowerBound)) * h
    }

    /// Where band k's point is drawn: at its frequency and gain (cuts: on the curve).
    func handle(_ k: Int, _ size: CGSize) -> CGPoint {
        let b = bands[k]
        let db = b.kind.hasGain ? Double(b.gainDB) : ParametricEQ.response(bands, at: Double(b.frequency))
        return CGPoint(x: Self.x(Double(b.frequency), size.width), y: Self.y(db, size.height))
    }

    // MARK: The graph

    var graph: some View {
        let size = Self.size, level = Float(track.mix.gainDB)
        return TimelineView(.periodic(from: .now, by: 1 / 30)) { _ in
            Canvas { ctx, sz in
                let w = sz.width, h = sz.height
                // Grid: octaves-ish frequencies, and ±6/12 dB.
                for f in [50.0, 100, 200, 500, 1000, 2000, 5000, 10000] {
                    let x = Self.x(f, w)
                    ctx.fill(Path(CGRect(x: x, y: 0, width: 0.5, height: h)), with: .color(.secondary.opacity(0.25)))
                    let label = f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))"
                    ctx.draw(Text(label).font(.system(size: 9)).foregroundStyle(.secondary),
                             at: CGPoint(x: x + 2, y: h - 7), anchor: .leading)
                }
                for db in [-12.0, -6, 0, 6, 12] {
                    let y = Self.y(db, h)
                    ctx.fill(Path(CGRect(x: 0, y: y, width: w, height: db == 0 ? 1 : 0.5)),
                             with: .color(.secondary.opacity(db == 0 ? 0.5 : 0.25)))
                    ctx.draw(Text(db == 0 ? "0 dB" : String(format: "%+.0f", db)).font(.system(size: 9)).foregroundStyle(.secondary),
                             at: CGPoint(x: 3, y: y - 6), anchor: .leading)
                }
                // The spectrum: before the EQ grey, after it (less the track's level) coloured.
                if let s = spectrum?.snapshot() {
                    for (values, color, shift) in [(s.pre, Color.gray.opacity(0.35), Float(0)),
                                                   (s.post, Color.teal.opacity(0.45), -level)] {
                        var p = Path()
                        p.move(to: CGPoint(x: 0, y: h))
                        for (i, v) in values.enumerated() {
                            p.addLine(to: CGPoint(x: Self.x(Spectrum.frequency(i), w), y: Self.spectrumY(v + shift, h)))
                        }
                        p.addLine(to: CGPoint(x: w, y: h))
                        p.closeSubpath()
                        ctx.fill(p, with: .color(color))
                    }
                    if let peaks = spectrum?.peakSnapshot().post {   // the peaks after the EQ, falling slowly
                        var p = Path()
                        for (i, v) in peaks.enumerated() {
                            let pt = CGPoint(x: Self.x(Spectrum.frequency(i), w), y: Self.spectrumY(v - level, h))
                            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                        }
                        ctx.stroke(p, with: .color(.teal.opacity(0.8)), lineWidth: 1)
                    }
                }
                // The selected band's own shape, then the whole curve.
                if let k = selected, bands.indices.contains(k), bands[k].on {
                    var p = Path()
                    for px in stride(from: CGFloat(0), through: w, by: 2) {
                        let pt = CGPoint(x: px, y: Self.y(ParametricEQ.response(bands[k], at: Self.frequency(px, w)), h))
                        if px == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                    }
                    ctx.stroke(p, with: .color(Self.colors[k].opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                }
                var curve = Path()
                for px in stride(from: CGFloat(0), through: w, by: 2) {
                    let pt = CGPoint(x: px, y: Self.y(ParametricEQ.response(bands, at: Self.frequency(px, w)), h))
                    if px == 0 { curve.move(to: pt) } else { curve.addLine(to: pt) }
                }
                ctx.stroke(curve, with: .color(.primary), lineWidth: 2)
                // The bands' points.
                for k in bands.indices {
                    let c = handle(k, sz), r: CGFloat = k == selected ? 7 : 5.5
                    let dot = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
                    if bands[k].on { ctx.fill(dot, with: .color(Self.colors[k])) }
                    ctx.stroke(dot, with: .color(k == selected ? .primary : Self.colors[k]), lineWidth: k == selected ? 2 : 1)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 4))
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { g in
            if dragging == nil {
                // Start: the nearest point within reach, else nothing (and deselect).
                let near = bands.indices.map { k -> (Int, CGFloat) in
                    let c = handle(k, size)
                    return (k, hypot(c.x - g.startLocation.x, c.y - g.startLocation.y))
                }.filter { $0.1 < 14 }.min { $0.1 < $1.1 }
                guard let k = near?.0 else { selected = nil; return }
                selected = k
                dragging = k
                controller.beginContinuousEdit()
            }
            guard let k = dragging, g.translation != .zero else { return }
            var b = bands
            b[k].on = true
            b[k].frequency = Float(Self.frequency(g.location.x, size.width))
            if b[k].kind.hasGain { b[k].gainDB = Float((Self.gain(g.location.y, size.height) * 2).rounded() / 2) }
            controller.setEQBands(track: ti, b)
        }.onEnded { _ in
            if dragging != nil { controller.endContinuousEdit("Change EQ") }
            dragging = nil
        })
        .help("Drag a point: across for its frequency, up and down for its gain. Grey: the track before the EQ; "
              + "coloured: after it, with a line at its recent peaks (while playing).")
    }

    // MARK: The selected band

    @ViewBuilder var editor: some View {
        HStack(spacing: 6) {
            if let k = selected, bands.indices.contains(k) {
                let b = bands[k]
                Picker("", selection: Binding(get: { b.kind }, set: { v in change(k, "Change EQ Band Type") { $0.kind = v } })) {
                    ForEach(EQBand.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().fixedSize()
                .overlay(alignment: .leading) {   // the band's colour
                    Circle().fill(Self.colors[k]).frame(width: 7, height: 7).offset(x: -9)
                }
                .padding(.leading, 9)
                Toggle("On", isOn: Binding(get: { b.on }, set: { v in change(k, v ? "Turn EQ Band On" : "Turn EQ Band Off") { $0.on = v } }))
                    .toggleStyle(.checkbox)
                bandKnob(k, label: frequencyText(b.frequency), "Frequency",
                         value: Binding(get: { log10(b.frequency) }, set: { v in edit(k) { $0.frequency = pow(10, v) } }),
                         range: log10(ParametricEQ.frequencies.lowerBound)...log10(ParametricEQ.frequencies.upperBound),
                         format: { frequencyText(pow(10, $0)) }, reset: nil)
                if b.kind.hasGain {
                    bandKnob(k, label: String(format: "%+.1f dB", b.gainDB), "Gain",
                             value: Binding(get: { b.gainDB }, set: { v in edit(k) { $0.gainDB = (v * 2).rounded() / 2 } }),
                             range: ParametricEQ.gains, centered: true,
                             format: { String(format: "%+.1f dB", ($0 * 2).rounded() / 2) },
                             reset: { change(k, "Reset EQ Band Gain") { $0.gainDB = 0 } })
                }
                if b.kind.hasWidth {
                    bandKnob(k, label: String(format: "%.2f oct", b.width), "Width",
                             value: Binding(get: { b.width }, set: { v in edit(k) { $0.width = v } }),
                             range: ParametricEQ.widths, format: { String(format: "%.2f oct", $0) }, reset: nil)
                }
            }
            Spacer(minLength: 0)
        }
        .font(.caption)
        .controlSize(.small)
        .frame(width: Self.size.width, height: 30)
    }

    /// A small knob and its value, for the selected band.
    func bandKnob(_ k: Int, label: String, _ name: String, value: Binding<Float>, range: ClosedRange<Float>,
                  centered: Bool = false, format: @escaping (Float) -> String, reset: (() -> Void)?) -> some View {
        HStack(spacing: 3) {
            Knob(controller: controller, value: value, range: range, centered: centered, size: 26,
                 actionName: "Change EQ", format: format, reset: reset ?? {})
            Text(label).monospacedDigit().fixedSize()
        }
        .help(name + ": drag up or down to turn (Option: finely)" + (reset == nil ? "" : "; double-click for 0 dB"))
    }

    func frequencyText(_ f: Float) -> String {
        f >= 1000 ? String(format: f >= 10000 ? "%.1f kHz" : "%.2f kHz", f / 1000) : String(format: "%.0f Hz", f)
    }

    /// A change in the middle of a slider drag.
    func edit(_ k: Int, _ change: (inout EQBand) -> Void) {
        var b = bands
        change(&b[k])
        controller.setEQBands(track: ti, b)
    }

    /// A change that's its own undo step.
    func change(_ k: Int, _ action: String, _ change: (inout EQBand) -> Void) {
        controller.beginContinuousEdit()
        edit(k, change)
        controller.endContinuousEdit(action)
    }
}
