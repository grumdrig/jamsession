import AppKit
import JamSessionCore
import SwiftUI

/// The session's timeline: a ruler, the song lane (songs as blocks whose edges
/// you drag; drag in empty space to add one), and each track's waveform.
/// Click in the ruler or tracks to move the playhead. Pinch or ⌘= / ⌘- to zoom.
final class TimelineNSView: NSView {
    weak var controller: SessionController?
    weak var labels: TrackLabelsView?

    static let rulerHeight: CGFloat = 22
    static let songHeight: CGFloat = 34
    static let trackHeight: CGFloat = 56
    static let edgeSlop: CGFloat = 5

    /// Zoom, in points per second of audio. 0 until the first layout fits the session.
    private(set) var pointsPerSecond: Double = 0
    private var playheadX: CGFloat = -10
    private var timer: Timer?

    private enum Drag {
        case none
        case scrub(Double)
        case edge(id: String, isStart: Bool)
        case create(from: Double, to: Double)
    }
    private var drag = Drag.none

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    var songTop: CGFloat { Self.rulerHeight }
    var tracksTop: CGFloat { Self.rulerHeight + Self.songHeight }
    var trackCount: Int { controller?.session.tracks.count ?? 0 }
    var duration: Double { controller?.duration ?? 0 }

    func x(_ t: Double) -> CGFloat { CGFloat(t * pointsPerSecond) }
    func time(_ x: CGFloat) -> Double { pointsPerSecond > 0 ? Double(x) / pointsPerSecond : 0 }

    // MARK: size and zoom

    func updateSize() {
        guard let scroll = enclosingScrollView else { return }
        let visibleWidth = scroll.contentView.bounds.width
        if pointsPerSecond == 0 && duration > 0 && visibleWidth > 0 {
            pointsPerSecond = fitZoom
            DispatchQueue.main.async { [weak self] in self?.applyTestingDefaults() }
        }
        let width = max(visibleWidth, x(duration) + 40)
        let height = max(scroll.contentView.bounds.height, tracksTop + CGFloat(trackCount) * Self.trackHeight + 8)
        if frame.size != CGSize(width: width, height: height) {
            setFrameSize(CGSize(width: width, height: height))
        }
        labels?.frame = NSRect(x: 0, y: 0, width: 240, height: height)
        labels?.needsDisplay = true
    }

    var fitZoom: Double {
        let w = (enclosingScrollView?.contentView.bounds.width ?? 800) - 40
        return duration > 0 ? max(0.01, Double(w) / duration) : 1
    }

    /// Zooms, keeping time `anchor` (default: the playhead if it's in view, else the middle) where it is.
    func zoom(to pps: Double, anchor: Double? = nil) {
        let vis = visibleRect
        let mid = time(vis.midX)
        let play = controller?.position ?? mid
        let t = anchor ?? (vis.minX...vis.maxX ~= x(play) ? play : mid)
        let screenX = x(t) - vis.minX
        pointsPerSecond = max(fitZoom, min(400, pps))
        updateSize()
        scroll(CGPoint(x: max(0, x(t) - screenX), y: vis.minY))
        needsDisplay = true
    }

    /// For testing: launch with `-testZoom <points per second> -testTime <seconds>
    /// -testSelect <song number>` to start zoomed, scrolled and with a song selected.
    private func applyTestingDefaults() {
        let d = UserDefaults.standard
        let zoom = d.double(forKey: "testZoom"), t = d.double(forKey: "testTime"), song = d.integer(forKey: "testSelect")
        if zoom > 0 { self.zoom(to: zoom, anchor: 0); scroll(CGPoint(x: x(t), y: 0)) }
        if let c = controller, song > 0, song <= c.session.songs.count { c.select(c.session.songs[song - 1].id) }
    }

    func zoom(by factor: Double, anchor: Double? = nil) { zoom(to: pointsPerSecond * factor, anchor: anchor) }
    func zoomToFit() { zoom(to: fitZoom, anchor: 0) }

    /// Scrolls so that start…end is in view, zooming out if needed.
    func reveal(_ start: Double, _ end: Double) {
        let vis = visibleRect
        if x(end) - x(start) > vis.width - 40 { zoom(to: Double(vis.width - 80) / (end - start), anchor: start) }
        let lo = x(start) - 20, hi = x(end) + 20
        if lo < visibleRect.minX || hi > visibleRect.maxX {
            scroll(CGPoint(x: max(0, lo - 0.1 * visibleRect.width), y: visibleRect.minY))
        }
    }

    override func magnify(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        zoom(by: 1 + event.magnification, anchor: time(p.x))
    }

    // MARK: playhead

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        guard window != nil else { return }
        controller?.window = window
        updateSize()
        timer = Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        guard let c = controller else { return }
        let t: Double
        if case .scrub(let s) = drag { t = s } else { t = c.position }
        let nx = x(t)
        guard abs(nx - playheadX) >= 0.5 else { return }
        setNeedsDisplay(NSRect(x: playheadX - 2, y: 0, width: 4, height: bounds.height))
        setNeedsDisplay(NSRect(x: nx - 2, y: 0, width: 4, height: bounds.height))
        playheadX = nx
        // Turn the page when the playhead runs off the right.
        if c.isPlaying && c.follow, case .none = drag {
            let vis = visibleRect
            if nx > vis.maxX - 20 || nx < vis.minX {
                scroll(CGPoint(x: max(0, nx - 0.1 * vis.width), y: vis.minY))
            }
        }
    }

    // MARK: drawing

    private func songColor(_ i: Int, _ song: Session.Song) -> NSColor {
        if !song.share { return NSColor.systemGray }
        let hue = (Double(i) * 0.618034).truncatingRemainder(dividingBy: 1)
        return NSColor(hue: hue, saturation: 0.45, brightness: 0.85, alpha: 1)
    }

    override func draw(_ dirty: NSRect) {
        guard let c = controller, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let session = c.session
        let vis = visibleRect
        NSColor.controlBackgroundColor.setFill()
        dirty.fill()

        let t0 = time(dirty.minX), t1 = time(dirty.maxX)

        // Song bands behind the tracks.
        for (i, s) in session.songs.enumerated() where s.end >= t0 && s.start <= t1 {
            let r = NSRect(x: x(s.start), y: tracksTop, width: x(s.end) - x(s.start), height: bounds.height - tracksTop)
            songColor(i, s).withAlphaComponent(s.id == c.selectedSongID ? 0.16 : 0.07).setFill()
            r.fill()
        }

        // Track lanes and waveforms.
        let wave = NSColor.systemTeal.withAlphaComponent(0.85)
        for (ti, track) in session.tracks.enumerated() {
            let top = tracksTop + CGFloat(ti) * Self.trackHeight
            let lane = NSRect(x: dirty.minX, y: top, width: dirty.width, height: Self.trackHeight)
            guard lane.intersects(dirty) else { continue }
            NSColor.separatorColor.setFill()
            NSRect(x: dirty.minX, y: top + Self.trackHeight - 1, width: dirty.width, height: 1).fill()
            let mid = top + Self.trackHeight / 2, half = Self.trackHeight / 2 - 4
            var rects: [CGRect] = []
            let clipPeaks = ti < c.peaks.count ? c.peaks[ti] : []
            var px = floor(dirty.minX)
            while px < dirty.maxX {
                let a = time(px), b = time(px + 1)
                var amp: Float = 0
                for (k, clip) in track.clips.enumerated() {
                    guard k < clipPeaks.count, let p = clipPeaks[k] else { continue }
                    let lo = max(a, clip.position), hi = min(b, clip.position + (clip.length ?? p.duration - clip.offset))
                    if hi > lo {
                        amp = max(amp, p.maxAmplitude(from: lo - clip.position + clip.offset,
                                                      to: hi - clip.position + clip.offset))
                    }
                }
                if amp > 0 {
                    let h = max(0.5, CGFloat(amp) * half)
                    rects.append(CGRect(x: px, y: mid - h, width: 1, height: 2 * h))
                }
                px += 1
            }
            ctx.setFillColor(wave.cgColor)
            ctx.fill(rects)
        }

        // Song edges across everything.
        for (i, s) in session.songs.enumerated() where s.end >= t0 && s.start <= t1 {
            songColor(i, s).withAlphaComponent(0.6).setFill()
            NSRect(x: x(s.start), y: tracksTop, width: 1, height: bounds.height - tracksTop).fill()
            NSRect(x: x(s.end) - 1, y: tracksTop, width: 1, height: bounds.height - tracksTop).fill()
        }

        drawRuler(dirty)
        drawSongs(session, c.selectedSongID, dirty)

        // The playhead.
        let t: Double
        if case .scrub(let s) = drag { t = s } else { t = c.position }
        playheadX = x(t)
        NSColor.systemRed.setFill()
        NSRect(x: playheadX - 0.75, y: 0, width: 1.5, height: bounds.height).fill()
    }

    private func drawRuler(_ dirty: NSRect) {
        let r = NSRect(x: dirty.minX, y: 0, width: dirty.width, height: Self.rulerHeight)
        guard r.intersects(dirty) else { return }
        NSColor.windowBackgroundColor.setFill()
        r.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: dirty.minX, y: Self.rulerHeight - 1, width: dirty.width, height: 1).fill()
        let steps: [Double] = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600]
        let step = steps.first { $0 * pointsPerSecond >= 70 } ?? 3600
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor]
        var t = floor(time(dirty.minX - 60) / step) * step
        while x(t) < dirty.maxX {
            if t >= 0 {
                NSColor.tertiaryLabelColor.setFill()
                NSRect(x: x(t), y: Self.rulerHeight - 7, width: 1, height: 6).fill()
                NSAttributedString(string: clock(t), attributes: attrs).draw(at: NSPoint(x: x(t) + 3, y: 3))
            }
            t += step
        }
    }

    private func drawSongs(_ session: Session, _ selected: String?, _ dirty: NSRect) {
        let lane = NSRect(x: dirty.minX, y: songTop, width: dirty.width, height: Self.songHeight)
        guard lane.intersects(dirty) else { return }
        NSColor.windowBackgroundColor.blended(withFraction: 0.04, of: .black)?.setFill()
        lane.fill()
        let t0 = time(dirty.minX), t1 = time(dirty.maxX)
        for (i, s) in session.songs.enumerated() where s.end >= t0 && s.start <= t1 {
            let r = NSRect(x: x(s.start), y: songTop + 3, width: max(2, x(s.end) - x(s.start)), height: Self.songHeight - 6)
            let path = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
            songColor(i, s).setFill()
            path.fill()
            if s.id == selected {
                NSColor.controlAccentColor.setStroke()
                path.lineWidth = 2.5
                path.stroke()
            }
            var name = s.name
            if s.nameGuessed { name += " ?" }
            if !s.fingerprint { name += "  ⊘" }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: s.nameGuessed ? NSFontManager.shared.convert(NSFont.systemFont(ofSize: 12, weight: .semibold), toHaveTrait: .italicFontMask)
                                     : NSFont.systemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: NSColor.black.withAlphaComponent(s.share ? 0.85 : 0.6)]
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            NSAttributedString(string: name, attributes: attrs).draw(at: NSPoint(x: r.minX + 6, y: r.minY + 6))
            NSGraphicsContext.restoreGraphicsState()
        }
        if case .create(let a, let b) = drag {
            let r = NSRect(x: x(min(a, b)), y: songTop + 3, width: abs(x(b) - x(a)), height: Self.songHeight - 6)
            NSColor.controlAccentColor.withAlphaComponent(0.3).setFill()
            NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
        }
    }

    // MARK: mouse

    private func edge(at p: NSPoint) -> (String, Bool)? {
        guard let c = controller, p.y >= songTop, p.y < tracksTop else { return nil }
        var best: (String, Bool, CGFloat)?
        for s in c.session.songs {
            for (isStart, t) in [(true, s.start), (false, s.end)] {
                let d = abs(x(t) - p.x)
                if d <= Self.edgeSlop && d < (best?.2 ?? .infinity) { best = (s.id, isStart, d) }
            }
        }
        return best.map { ($0.0, $0.1) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for a in trackingAreas { removeTrackingArea(a) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        (edge(at: p) != nil ? NSCursor.resizeLeftRight : NSCursor.arrow).set()
    }

    override func mouseDown(with event: NSEvent) {
        guard let c = controller else { return }
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        let t = max(0, min(duration, time(p.x)))
        if p.y >= songTop && p.y < tracksTop {
            if let (id, isStart) = edge(at: p) {
                c.select(id)
                c.beginContinuousEdit()
                drag = .edge(id: id, isStart: isStart)
            } else if let i = c.session.songIndex(at: t) {
                let id = c.session.songs[i].id
                c.select(id)
                if event.clickCount == 2 { c.playSong(id) }
                drag = .none
            } else {
                c.select(nil)
                drag = .create(from: t, to: t)
            }
        } else {
            c.select(c.session.songIndex(at: t).map { c.session.songs[$0].id })
            drag = .scrub(t)
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let c = controller else { return }
        autoscroll(with: event)
        let p = convert(event.locationInWindow, from: nil)
        let t = max(0, min(duration, time(p.x)))
        switch drag {
        case .none: return
        case .scrub: drag = .scrub(t)
        case .create(let a, _): drag = .create(from: a, to: t)
        case .edge(let id, let isStart):
            guard let i = c.session.songIndex(id) else { return }
            let s = c.session.songs[i]
            c.update { $0.setSong(id, start: isStart ? t : s.start, end: isStart ? s.end : t, duration: duration) }
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let c = controller else { return }
        switch drag {
        case .none: break
        case .scrub(let t): c.seek(to: t)
        case .edge: c.endContinuousEdit("Move Song Edge")
        case .create(let a, let b):
            if abs(b - a) >= Session.minSongLength {
                var id: String?
                c.modify("Add Song") { id = $0.addSong(start: a, end: b, duration: duration) }
                c.select(id)
            }
        }
        drag = .none
        needsDisplay = true
    }
}

/// The track names, floating over the left edge of the timeline: it scrolls
/// vertically with the tracks but stays put horizontally. (Drawing them in the
/// timeline itself, pinned to the visible edge, leaves copies behind when
/// AppKit reuses already-drawn content on scrolling.)
final class TrackLabelsView: NSView {
    weak var controller: SessionController?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }   // clicks go to the timeline

    override func draw(_ dirty: NSRect) {
        guard let c = controller else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.labelColor]
        for (ti, track) in c.session.tracks.enumerated() {
            let top = TimelineNSView.rulerHeight + TimelineNSView.songHeight + CGFloat(ti) * TimelineNSView.trackHeight
            let str = NSAttributedString(string: track.name + (track.mix.mute ? " (muted)" : ""), attributes: attrs)
            let size = str.size()
            let r = NSRect(x: 6, y: top + 4, width: size.width + 10, height: size.height + 2)
            NSColor.windowBackgroundColor.withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
            str.draw(at: NSPoint(x: r.minX + 5, y: r.minY + 1))
        }
    }
}

/// The timeline in a scroll view, for SwiftUI.
struct TimelineRepresentable: NSViewRepresentable {
    let controller: SessionController

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        let view = TimelineNSView()
        view.controller = controller
        scroll.documentView = view
        controller.timeline = view
        let labels = TrackLabelsView()
        labels.controller = controller
        view.labels = labels
        scroll.addFloatingSubview(labels, for: .horizontal)
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: scroll,
                                               queue: .main) { [weak view] _ in
            MainActor.assumeIsolated { view?.updateSize() }
        }
        scroll.postsFrameChangedNotifications = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? TimelineNSView else { return }
        view.controller = controller
        controller.timeline = view
        view.updateSize()
        view.needsDisplay = true
        view.labels?.needsDisplay = true
    }
}
