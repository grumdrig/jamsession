// Draws the app icon, a jam jar with music notes on its label, into
// App/Assets.xcassets/AppIcon.appiconset at every size macOS wants.
//
//     swift Tools/make-icon.swift
import AppKit

let canvas: CGFloat = 1024

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

func gradient(_ c: CGContext, _ colors: [CGColor], from a: CGPoint, to b: CGPoint) {
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
    c.drawLinearGradient(g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

func draw(_ c: CGContext) {
    // (CoreGraphics: y goes up.) The jar sits in Apple's icon grid, ~824 px of 1024.
    let body = CGRect(x: 222, y: 112, width: 580, height: 600)
    let bodyPath = CGPath(roundedRect: body, cornerWidth: 120, cornerHeight: 120, transform: nil)

    // Shadow under the jar.
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -18), blur: 40, color: color(0x000000, 0.45))
    c.addPath(bodyPath); c.setFillColor(color(0x5a1028)); c.fillPath()
    c.restoreGState()

    // Glass, then the jam inside it (a little in from the glass, up to a wavy top).
    c.saveGState()
    c.addPath(bodyPath); c.clip()
    gradient(c, [color(0xdfe9f0, 0.9), color(0xb8c7d2, 0.9)], from: CGPoint(x: body.minX, y: 0), to: CGPoint(x: body.maxX, y: 0))
    let jamTop: CGFloat = 640
    let jam = CGMutablePath()
    jam.move(to: CGPoint(x: body.minX, y: body.minY))
    jam.addLine(to: CGPoint(x: body.minX, y: jamTop))
    jam.addCurve(to: CGPoint(x: body.midX, y: jamTop + 6), control1: CGPoint(x: body.minX + 120, y: jamTop + 30),
                 control2: CGPoint(x: body.midX - 120, y: jamTop - 22))
    jam.addCurve(to: CGPoint(x: body.maxX, y: jamTop), control1: CGPoint(x: body.midX + 120, y: jamTop + 34),
                 control2: CGPoint(x: body.maxX - 120, y: jamTop - 18))
    jam.addLine(to: CGPoint(x: body.maxX, y: body.minY))
    jam.closeSubpath()
    c.addPath(jam); c.clip()
    gradient(c, [color(0xd42a5a), color(0x8a1238)], from: CGPoint(x: body.minX, y: body.maxY), to: CGPoint(x: body.maxX, y: body.minY))
    // Seeds and darker swirls in the jam.
    c.setFillColor(color(0x5e0a26, 0.55))
    for (x, y, r) in [(300, 220, 9), (720, 260, 8), (680, 600, 7), (330, 600, 8), (760, 450, 7), (270, 420, 7),
                      (520, 180, 8), (610, 620, 6), (420, 630, 6)] as [(CGFloat, CGFloat, CGFloat)] {
        c.fillEllipse(in: CGRect(x: x - r, y: y - r * 0.7, width: 2 * r, height: 1.4 * r))
    }
    c.restoreGState()

    // The glass's edge and its shine.
    c.addPath(bodyPath); c.setStrokeColor(color(0xffffff, 0.55)); c.setLineWidth(10); c.strokePath()
    c.saveGState()
    c.addPath(CGPath(roundedRect: CGRect(x: body.minX + 44, y: body.minY + 120, width: 46, height: 420),
                     cornerWidth: 23, cornerHeight: 23, transform: nil))
    c.setFillColor(color(0xffffff, 0.38)); c.fillPath()
    c.addPath(CGPath(roundedRect: CGRect(x: body.minX + 108, y: body.minY + 420, width: 22, height: 120),
                     cornerWidth: 11, cornerHeight: 11, transform: nil))
    c.setFillColor(color(0xffffff, 0.3)); c.fillPath()
    c.restoreGState()

    // The neck.
    let neck = CGRect(x: 282, y: 700, width: 460, height: 48)
    c.addPath(CGPath(roundedRect: neck, cornerWidth: 14, cornerHeight: 14, transform: nil))
    c.setFillColor(color(0xcdd9e2)); c.fillPath()

    // A gingham cloth over the lid, tied with string, its edge scalloped.
    let cloth = CGMutablePath()
    let top: CGFloat = 912, hem: CGFloat = 730, l: CGFloat = 196, r: CGFloat = 828
    cloth.move(to: CGPoint(x: 268, y: top))
    cloth.addCurve(to: CGPoint(x: 756, y: top), control1: CGPoint(x: 380, y: top + 34), control2: CGPoint(x: 644, y: top + 34))
    cloth.addCurve(to: CGPoint(x: r, y: hem + 30), control1: CGPoint(x: 800, y: top - 20), control2: CGPoint(x: r, y: hem + 110))
    let scallops = 7
    for i in 0..<scallops {
        let x0 = r - (r - l) * CGFloat(i) / CGFloat(scallops), x1 = r - (r - l) * CGFloat(i + 1) / CGFloat(scallops)
        cloth.addQuadCurve(to: CGPoint(x: x1, y: hem + 30), control: CGPoint(x: (x0 + x1) / 2, y: hem - 26))
    }
    cloth.addCurve(to: CGPoint(x: 268, y: top), control1: CGPoint(x: l, y: hem + 110), control2: CGPoint(x: 224, y: top - 20))
    cloth.closeSubpath()
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: color(0x000000, 0.35))
    c.addPath(cloth); c.setFillColor(color(0xffffff)); c.fillPath()
    c.restoreGState()
    c.saveGState()
    c.addPath(cloth); c.clip()
    let check: CGFloat = 46
    c.setFillColor(color(0xd8263c, 0.55))
    var x: CGFloat = 150
    while x < 880 { c.fill(CGRect(x: x, y: 680, width: check, height: 280)); x += 2 * check }
    var y: CGFloat = 690
    while y < 960 { c.fill(CGRect(x: 150, y: y, width: 730, height: check)); y += 2 * check }
    // Shade the folds.
    gradient(c, [color(0x000000, 0), color(0x000000, 0.18)], from: CGPoint(x: 0, y: top), to: CGPoint(x: 0, y: hem))
    c.restoreGState()
    // The string.
    c.setStrokeColor(color(0x8a5a2b)); c.setLineWidth(12); c.setLineCap(.round)
    c.move(to: CGPoint(x: 258, y: 786)); c.addCurve(to: CGPoint(x: 766, y: 786),
        control1: CGPoint(x: 420, y: 760), control2: CGPoint(x: 604, y: 760)); c.strokePath()

    // The label, with music notes on it.
    let label = CGRect(x: 290, y: 250, width: 444, height: 290)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -4), blur: 10, color: color(0x000000, 0.3))
    c.addPath(CGPath(roundedRect: label, cornerWidth: 34, cornerHeight: 34, transform: nil))
    c.setFillColor(color(0xfbf1d8)); c.fillPath()
    c.restoreGState()
    c.addPath(CGPath(roundedRect: label.insetBy(dx: 16, dy: 16), cornerWidth: 22, cornerHeight: 22, transform: nil))
    c.setStrokeColor(color(0xb5462e)); c.setLineWidth(6); c.strokePath()
    drawNotes(c, in: label.insetBy(dx: 40, dy: 40))
}

/// A beamed pair of eighth notes and a single eighth note, drawn by hand.
func drawNotes(_ c: CGContext, in r: CGRect) {
    c.setFillColor(color(0x4a1a12)); c.setStrokeColor(color(0x4a1a12))
    func head(_ x: CGFloat, _ y: CGFloat) {
        c.saveGState()
        c.translateBy(x: x, y: y); c.rotate(by: -0.42)
        c.fillEllipse(in: CGRect(x: -30, y: -21, width: 60, height: 42))
        c.restoreGState()
    }
    func stem(_ x: CGFloat, _ y0: CGFloat, _ y1: CGFloat) { c.fill(CGRect(x: x - 5, y: y0, width: 10, height: y1 - y0)) }
    // The beamed pair.
    let a = CGPoint(x: r.minX + 62, y: r.minY + 40), b = CGPoint(x: r.minX + 182, y: r.minY + 66)
    head(a.x, a.y); head(b.x, b.y)
    let ta: CGFloat = 168, tb: CGFloat = 194
    stem(a.x + 25, a.y + 6, a.y + ta); stem(b.x + 25, b.y + 6, b.y + tb - 26 + 26)
    let beam = CGMutablePath()
    beam.move(to: CGPoint(x: a.x + 20, y: a.y + ta)); beam.addLine(to: CGPoint(x: b.x + 30, y: b.y + tb))
    beam.addLine(to: CGPoint(x: b.x + 30, y: b.y + tb - 30)); beam.addLine(to: CGPoint(x: a.x + 20, y: a.y + ta - 30))
    beam.closeSubpath(); c.addPath(beam); c.fillPath()
    // The single note, with its flag.
    let s = CGPoint(x: r.minX + 300, y: r.minY + 52)
    head(s.x, s.y)
    stem(s.x + 25, s.y + 6, s.y + 176)
    let flag = CGMutablePath()
    flag.move(to: CGPoint(x: s.x + 30, y: s.y + 176))
    flag.addCurve(to: CGPoint(x: s.x + 74, y: s.y + 70), control1: CGPoint(x: s.x + 40, y: s.y + 130),
                  control2: CGPoint(x: s.x + 96, y: s.y + 124))
    flag.addCurve(to: CGPoint(x: s.x + 30, y: s.y + 138), control1: CGPoint(x: s.x + 70, y: s.y + 108),
                  control2: CGPoint(x: s.x + 38, y: s.y + 112))
    flag.closeSubpath(); c.addPath(flag); c.fillPath()
}

func render(_ size: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    let c = ctx.cgContext
    c.scaleBy(x: CGFloat(size) / canvas, y: CGFloat(size) / canvas)
    c.interpolationQuality = .high
    draw(c)
    ctx.flushGraphics()
    return rep.representation(using: .png, properties: [:])!
}

let dir = URL(fileURLWithPath: "App/Assets.xcassets/AppIcon.appiconset")
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
var images: [[String: String]] = []
for pt in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"
        try render(pt * scale).write(to: dir.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(pt)x\(pt)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["version": 1, "author": "xcode"]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: dir.appendingPathComponent("Contents.json"))
try Data(#"{"info":{"version":1,"author":"xcode"}}"#.utf8).write(to: dir.deletingLastPathComponent().appendingPathComponent("Contents.json"))
print("Wrote \(images.count) images to \(dir.path)")
