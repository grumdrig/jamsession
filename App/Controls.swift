import AVFoundation
import JamSessionCore
import SwiftUI

let reverbRooms: [(String, Int)] = [
    ("Small room", AVAudioUnitReverbPreset.smallRoom), ("Medium room", .mediumRoom),
    ("Large room", .largeRoom), ("Medium hall", .mediumHall), ("Large hall", .largeHall),
    ("Plate", .plate), ("Medium chamber", .mediumChamber), ("Large chamber", .largeChamber),
    ("Cathedral", .cathedral),
].map { ($0.0, $0.1.rawValue) }

/// A slider whose whole drag is one undo step. Double-click the value to reset it.
/// In song view, `marker` marks the session's value, and when the song has its
/// own value (`overridden`), the label is highlighted and ↺ goes back to the session's.
struct LabeledSlider: View {
    let controller: SessionController
    let label: String
    let unit: String
    let range: ClosedRange<Float>
    @Binding var value: Float
    var actionName: String?
    var marker: Float?
    var overridden = false
    var reset: (() -> Void)?
    /// For settings with a middle (pan, EQ): the bar's colour runs from the
    /// middle to the value.
    var centered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text(label).font(.caption)
                    .foregroundStyle(overridden ? Color.accentColor : .primary)
                    .fontWeight(overridden ? .semibold : .regular)
                Spacer()
                if overridden, let reset, let marker {
                    Button(action: reset) { Image(systemName: "arrow.uturn.backward") }
                        .buttonStyle(.borderless).controlSize(.mini)
                        .help("Back to the session's setting (\(format(marker)))")
                }
                Text(format(value))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .onTapGesture(count: 2) {
                        if let reset { reset(); return }
                        controller.beginContinuousEdit()
                        value = range.contains(0) ? 0 : range.lowerBound
                        controller.endContinuousEdit("Reset \(label)")
                    }
            }
            Group {
                if centered {
                    CenteredSlider(value: $value, range: range) { editing in
                        if editing { controller.beginContinuousEdit() }
                        else { controller.endContinuousEdit(actionName ?? "Change \(label)") }
                    }
                } else {
                    Slider(value: $value, in: range) { editing in
                        if editing { controller.beginContinuousEdit() }
                        else { controller.endContinuousEdit(actionName ?? "Change \(label)") }
                    }
                    .controlSize(.small)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let marker {
                    GeometryReader { g in
                        let inset: CGFloat = 7
                        let f = CGFloat((max(range.lowerBound, min(range.upperBound, marker)) - range.lowerBound)
                                        / (range.upperBound - range.lowerBound))
                        Image(systemName: "triangle.fill").resizable().frame(width: 7, height: 5)
                            .foregroundStyle(.secondary)
                            .position(x: inset + f * (g.size.width - 2 * inset), y: g.size.height + 2)
                    }
                    .allowsHitTesting(false)
                    .help("The session's setting")
                }
            }
        }
    }

    func format(_ v: Float) -> String {
        unit.isEmpty ? String(format: "%.2f", v)
            : String(format: unit == "dB" ? "%+.1f %@" : "%.1f %@", v, unit)
    }
}

/// A slider whose coloured bar runs from the middle of its range to the
/// value, either way (for pan and EQ), sized like a small Slider.
struct CenteredSlider: View {
    @Binding var value: Float
    let range: ClosedRange<Float>
    let onEditingChanged: (Bool) -> Void
    @State private var dragging = false
    static let inset: CGFloat = 7   // the knob's radius: where the ends of the range sit

    var body: some View {
        GeometryReader { g in
            let w = g.size.width - 2 * Self.inset, midY = g.size.height / 2
            let span = range.upperBound - range.lowerBound
            let f = CGFloat((max(range.lowerBound, min(range.upperBound, value)) - range.lowerBound) / span)
            let mid = CGFloat((max(range.lowerBound, min(range.upperBound, 0)) - range.lowerBound) / span)
            let x = Self.inset + f * w, mx = Self.inset + mid * w
            ZStack(alignment: .topLeading) {
                Capsule().fill(Color.secondary.opacity(0.25))
                    .frame(width: g.size.width - 4, height: 4)
                    .position(x: g.size.width / 2, y: midY)
                Capsule().fill(Color.accentColor)
                    .frame(width: max(2, abs(x - mx)), height: 4)
                    .position(x: (x + mx) / 2, y: midY)
                Rectangle().fill(Color.secondary.opacity(0.6))   // the middle
                    .frame(width: 1, height: 8)
                    .position(x: mx, y: midY)
                Circle().fill(.white)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.15), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
                    .frame(width: 14, height: 14)
                    .position(x: x, y: midY)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { d in
                    if !dragging { dragging = true; onEditingChanged(true) }
                    let f = max(0, min(1, (d.location.x - Self.inset) / max(1, w)))
                    value = range.lowerBound + Float(f) * span
                }
                .onEnded { _ in dragging = false; onEditingChanged(false) })
        }
        .frame(height: 18)
    }
}

/// A small toggle button with an icon and a light that's lit when it's on.
struct LightToggle: View {
    let symbol: String
    let isOn: Bool
    var color: Color = .green
    let help: String
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 3) {
                Circle().fill(isOn ? color : Color.secondary.opacity(0.25)).frame(width: 6, height: 6)
                    .shadow(color: isOn ? color.opacity(0.8) : .clear, radius: 2)
                Image(systemName: symbol).font(.system(size: 12))
                    .foregroundStyle(isOn ? .primary : .tertiary)
            }
            .padding(.horizontal, 3).padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(help + (isOn ? " (on)" : " (off)"))
    }
}

/// An instrument's icon, as a template image (so menus can show it too): SF
/// Symbols where there's one, a bass clef for bass, and a drawn drum for drums.
struct InstrumentIcon: View {
    let instrument: Session.Instrument
    var size: CGFloat = 16

    var body: some View {
        Image(nsImage: instrumentImage(instrument, size: size))
            .frame(width: size + 4, height: size + 2)
    }
}

@MainActor private var instrumentImages: [String: NSImage] = [:]

@MainActor func instrumentImage(_ inst: Session.Instrument, size: CGFloat) -> NSImage {
    let key = "\(inst.rawValue)-\(size)"
    if let img = instrumentImages[key] { return img }
    let symbol: String? = switch inst {
    case .vocals: "music.mic"
    case .keys: "pianokeys"
    case .other: "music.note"
    case .guitar, .bass, .drums: nil
    }
    var img: NSImage
    if let symbol, let s = NSImage(systemSymbolName: symbol, accessibilityDescription: inst.title)?
        .withSymbolConfiguration(.init(pointSize: size * 0.9, weight: .regular)) {
        img = s
    } else {
        img = NSImage(size: NSSize(width: size, height: size), flipped: true) { r in
            let w = r.width, h = r.height
            NSColor.black.set()
            if inst == .guitar {
                // One guitar, tilted: a filled body (two bouts, with a sound
                // hole), the neck, and the headstock.
                let t = NSAffineTransform()
                t.translateX(by: w / 2, yBy: h / 2)
                t.rotate(byDegrees: 45)
                t.translateX(by: -w / 2, yBy: -h / 2)
                let body = NSBezierPath()
                body.appendOval(in: NSRect(x: w * 0.27, y: h * 0.56, width: w * 0.46, height: h * 0.40))
                body.appendOval(in: NSRect(x: w * 0.33, y: h * 0.36, width: w * 0.34, height: h * 0.30))
                body.windingRule = .nonZero
                body.transform(using: t as AffineTransform)
                body.fill()
                NSColor.clear.set()
                let hole = NSBezierPath(ovalIn: NSRect(x: w * 0.43, y: h * 0.56, width: w * 0.14, height: h * 0.14))
                hole.transform(using: t as AffineTransform)
                NSGraphicsContext.current?.compositingOperation = .clear
                hole.fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                NSColor.black.set()
                let neck = NSBezierPath(rect: NSRect(x: w * 0.455, y: h * 0.08, width: w * 0.09, height: h * 0.34))
                neck.append(NSBezierPath(roundedRect: NSRect(x: w * 0.42, y: h * 0.0, width: w * 0.16, height: h * 0.13),
                                         xRadius: w * 0.03, yRadius: w * 0.03))
                neck.transform(using: t as AffineTransform)
                neck.fill()
            } else if inst == .bass {
                let str = NSAttributedString(string: "𝄢", attributes: [.font: NSFont.systemFont(ofSize: h * 1.1)])
                let sz = str.size()
                str.draw(at: NSPoint(x: (w - sz.width) / 2, y: (h - sz.height) / 2 - h * 0.05))
            } else {
                let lw = max(1, w / 12)
                let top = NSRect(x: w * 0.1, y: h * 0.38, width: w * 0.8, height: h * 0.24)
                let body = NSBezierPath(ovalIn: top)
                body.move(to: NSPoint(x: top.minX, y: top.midY))
                body.line(to: NSPoint(x: top.minX, y: h * 0.8))
                body.curve(to: NSPoint(x: top.maxX, y: h * 0.8), controlPoint1: NSPoint(x: w * 0.3, y: h * 0.98),
                           controlPoint2: NSPoint(x: w * 0.7, y: h * 0.98))
                body.line(to: NSPoint(x: top.maxX, y: top.midY))
                body.lineWidth = lw
                body.stroke()
                let sticks = NSBezierPath()
                sticks.move(to: NSPoint(x: w * 0.18, y: h * 0.05)); sticks.line(to: NSPoint(x: w * 0.6, y: h * 0.45))
                sticks.move(to: NSPoint(x: w * 0.82, y: h * 0.05)); sticks.line(to: NSPoint(x: w * 0.4, y: h * 0.45))
                sticks.lineWidth = lw
                sticks.lineCapStyle = .round
                sticks.stroke()
            }
            return true
        }
    }
    img.isTemplate = true
    instrumentImages[key] = img
    return img
}

extension Session.Instrument {
    var title: String {
        switch self {
        case .guitar: "Guitar"
        case .bass: "Bass"
        case .drums: "Drums"
        case .vocals: "Vocals"
        case .keys: "Keys"
        case .other: "Other"
        }
    }
}

/// A horizontal peak meter, -60…0 dBFS.
/// A level meter, -60…0 dB, with a peak-hold tick: the highest recent level
/// stays marked for a moment and then falls back.
struct MeterBar: View {
    @ObservedObject var controller: SessionController
    let track: Int?      // nil: the master
    @State private var hold = PeakHold()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !controller.isPlaying)) { context in
            let peak = controller.meterLevel(track)
            let db = Double(20 * log10(max(peak, 1e-6)))
            let held = controller.isPlaying ? hold.update(db, at: context.date) : -100
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.15))
                    Capsule().fill(Self.color(db))
                        .frame(width: g.size.width * Self.fraction(db))
                    if held > -60 {
                        Rectangle().fill(Self.color(held))
                            .frame(width: 2)
                            .offset(x: max(0, g.size.width * Self.fraction(held) - 2))
                    }
                }
            }
            .frame(height: 4)
        }
        .help("Level while playing; the tick marks the recent peak")
    }

    static func fraction(_ db: Double) -> CGFloat { CGFloat(max(0, min(1, (db + 60) / 60))) }
    static func color(_ db: Double) -> Color { db > -3 ? .red : db > -12 ? .yellow : .green }
}

/// The peak a meter holds: kept for 1 s, then falling at 20 dB a second.
/// A class, so the meter can update it as it draws.
final class PeakHold {
    private var db = -100.0
    private var since = Date.distantPast

    func update(_ level: Double, at now: Date) -> Double {
        let age = now.timeIntervalSince(since)
        let current = age < 1 ? db : db - (age - 1) * 20
        if level >= current {
            db = level; since = now
            return level
        }
        return current
    }
}

/// A round knob for pan, turned by dragging up (right) or down (left): a
/// pointer, and an arc from the top (centre) to the value. Double-click
/// centres it. The drag is one undo step.
struct PanKnob: View {
    let controller: SessionController
    @Binding var value: Float          // -1 (left) ... 1 (right)
    var tint: Color = .accentColor
    let actionName: String
    let reset: () -> Void
    @State private var start: Float?
    static let size: CGFloat = 20
    static let travel: CGFloat = 150   // points of drag from hard left to hard right

    static func format(_ v: Float) -> String {
        let p = Int((abs(v) * 90).rounded())   // like an angle: 90 is hard left or right
        return p == 0 ? "C" : (v < 0 ? "L" : "R") + " \(p)"
    }

    var body: some View {
        let v = max(-1, min(1, value))
        let sweep = 135.0   // degrees either side of the top
        ZStack {
            Circle().fill(Color(nsColor: .controlColor))
                .overlay(Circle().strokeBorder(Color.secondary.opacity(0.5), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.2), radius: 0.5, y: 0.5)
            Arc(from: 0, to: Double(v) * sweep)
                .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .padding(1.5)
            Capsule().fill(Color.primary)
                .frame(width: 2, height: Self.size / 2 - 3)
                .offset(y: -(Self.size / 4) + 0.5)
                .rotationEffect(.degrees(Double(v) * sweep))
        }
        .frame(width: Self.size, height: Self.size)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { d in
                if start == nil { start = value; controller.beginContinuousEdit() }
                let n = (start ?? 0) - Float(d.translation.height / Self.travel) * 2
                value = max(-1, min(1, abs(n) < 0.02 ? 0 : n))   // a little catch at the centre
            }
            .onEnded { d in
                start = nil
                controller.endContinuousEdit(actionName)
                if d.translation == .zero, NSApp.currentEvent?.clickCount == 2 { reset() }
            })
        .overlay(alignment: .top) {
            if start != nil {
                Text(Self.format(value))
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(.regularMaterial, in: Capsule())
                    .offset(y: -16)
                    .fixedSize()
            }
        }
    }

    /// An arc around the knob's edge, in degrees clockwise from the top.
    struct Arc: Shape {
        let from: Double, to: Double
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.addArc(center: CGPoint(x: r.midX, y: r.midY), radius: min(r.width, r.height) / 2,
                     startAngle: .degrees(min(from, to) - 90), endAngle: .degrees(max(from, to) - 90),
                     clockwise: false)
            return p
        }
    }
}
