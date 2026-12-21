import AppKit
import JamSessionCore
import SwiftUI

/// The session's timeline: a ruler, the song lane (songs as blocks whose edges
/// you drag; drag in empty space to add one), and each track's waveform.
/// Click in the ruler or tracks to move the playhead. Pinch or ⌘= / ⌘- to zoom.
final class TimelineNSView: NSView, NSTextFieldDelegate, NSPopoverDelegate {
    weak var controller: SessionController?

    static let rulerHeight: CGFloat = 22
    static let songHeight: CGFloat = 50   // two lines: the title, then the fades
    static let trackHeight: CGFloat = 64
    static let edgeSlop: CGFloat = 5

    /// Zoom, in points per second of audio. 0 until the first layout fits the session.
    private(set) var pointsPerSecond: Double = 0 { didSet { reportSpan() } }

    /// Tells the controller where the timeline's scrolled and zoomed to (after this update).
    func reportSpan() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let scroll = enclosingScrollView else { return }
            controller?.setTimelineSpan(.init(scrollX: scroll.contentView.bounds.minX, pointsPerSecond: pointsPerSecond,
                                              width: scroll.contentView.bounds.width))
        }
    }
    private var playheadX: CGFloat = -10
    private var timer: Timer?

    private enum Drag {
        case none
        /// Dragging in the lanes selects a span of the timeline; a click (no
        /// movement) moves the playhead and clears the selection.
        case select(anchor: Double, startX: CGFloat, moved: Bool)
        case edge(id: String, isStart: Bool)
        /// Dragging the song lane scrolls the view; a click without moving
        /// selects (or deselects) on mouse up. `song` is the title clicked, if any.
        case pan(startX: CGFloat, startScroll: CGFloat, song: String?, moved: Bool)
        case trim(song: String, track: String, isStart: Bool)
        /// Dragging a song's fade slider.
        case fade(id: String, out: Bool)
    }
    private var drag = Drag.none

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    // From the top: the song lane, the tracks, and the time ruler along the
    // bottom. The song lane and the ruler stay in view (drawn over the
    // tracks), and only the tracks scroll up and down between them.
    var songTop: CGFloat { visibleRect.minY }
    /// Where the tracks start in the view (they scroll under the song lane).
    var tracksTop: CGFloat { Self.songHeight }
    /// Below the song lane, where the tracks show.
    var lanesTop: CGFloat { songTop + Self.songHeight }
    var rulerTop: CGFloat { visibleRect.maxY - Self.rulerHeight }
    /// The selected track's settings open below it (below a stereo pair's
    /// lower half), in this much room; the tracks after it move down.
    static let editorHeight: CGFloat = 100
    static func contentHeight(tracks: Int, editor: Bool) -> CGFloat {
        songHeight + CGFloat(tracks) * trackHeight + (editor ? editorHeight : 0) + rulerHeight
    }
    /// The top of a track's lane.
    func trackTop(_ ti: Int) -> CGFloat {
        tracksTop + CGFloat(ti) * Self.trackHeight
            + (controller?.editorAfterIndex.map { ti > $0 } == true ? Self.editorHeight : 0)
    }
    /// The track whose lane is at y (nil: the editor, or outside the tracks).
    func trackIndex(at y: CGFloat) -> Int? {
        (0..<trackCount).first { y >= trackTop($0) && y < trackTop($0) + Self.trackHeight }
    }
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
            fitted = true
            DispatchQueue.main.async { [weak self] in self?.applyTestingDefaults() }
        } else if fitted && duration > 0 && visibleWidth > 0 && abs(pointsPerSecond - fitZoom) > 1e-9 {
            pointsPerSecond = fitZoom   // the view changed width while fitted: still fit
            needsDisplay = true
        }
        let width = max(visibleWidth, x(duration) + 16)
        let height = max(scroll.contentView.bounds.height,
                         Self.contentHeight(tracks: trackCount, editor: controller?.editorAfterIndex != nil))
        controller?.setTimelineHeight(height)
        if frame.size != CGSize(width: width, height: height) {
            setFrameSize(CGSize(width: width, height: height))
        }
        needsDisplay = true   // the pinned song lane and ruler move with the visible area's edges
    }

    /// Whether the whole recording is in view (zoomed to fit): it stays so as the view resizes.
    private var fitted = false

    var fitZoom: Double {
        let w = (enclosingScrollView?.contentView.bounds.width ?? 800) - 16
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
        fitted = pointsPerSecond <= fitZoom * 1.0001
        updateSize()
        scroll(CGPoint(x: max(0, x(t) - screenX), y: vis.minY))
        needsDisplay = true
    }

    /// For testing: launch with `-testZoom <points per second> -testTime <seconds>
    /// -testSelect <song number> -testSongView YES -testOverride YES` to start zoomed,
    /// scrolled, with a song active, in song view, and overriding its settings.
    private func applyTestingDefaults() {
        let d = UserDefaults.standard
        let zoom = d.double(forKey: "testZoom"), t = d.double(forKey: "testTime"), song = d.integer(forKey: "testSelect")
        if zoom > 0 { self.zoom(to: zoom, anchor: 0); scroll(CGPoint(x: x(t), y: 0)) }
        if let c = controller, song > 0, song <= c.session.songs.count { c.goToSong(c.session.songs[song - 1].id) }
        if let c = controller, d.bool(forKey: "testSongView") { c.zoomToSong() }
        if let c = controller, let t = d.string(forKey: "testTrack") { c.selectTrack(t) }   // a track id
        if let c = controller, d.bool(forKey: "testOverride") { c.overrideSongs = true }
        if let c = controller, let t = d.string(forKey: "testSolo") { c.soloed = [t] }   // a track id
    }

    func zoom(by factor: Double, anchor: Double? = nil) { zoom(to: pointsPerSecond * factor, anchor: anchor) }
    /// Fits the whole session in view; if it already is, zooms back in to
    /// about ten minutes around the playhead.
    func zoomToFit() {
        if pointsPerSecond > fitZoom * 1.001 || duration <= 600 { zoom(to: fitZoom, anchor: 0); return }
        let t = controller?.position ?? 0, width = visibleRect.width
        zoom(to: Double(width) / 600, anchor: t)
        scroll(CGPoint(x: max(0, x(t) - width / 2), y: visibleRect.minY))
    }

    /// Scrolls so that start…end is in view, zooming out if needed.
    func reveal(_ start: Double, _ end: Double) {
        let vis = visibleRect
        if x(end) - x(start) > vis.width - 40 { zoom(to: Double(vis.width - 80) / (end - start), anchor: start) }
        let lo = x(start) - 20, hi = x(end) + 20
        if lo < visibleRect.minX || hi > visibleRect.maxX {
            scroll(CGPoint(x: max(0, lo - 0.1 * visibleRect.width), y: visibleRect.minY))
        }
    }

    /// Scrolls sideways by `dx` points (positive: later).
    func pan(by dx: Double) {
        let vis = visibleRect
        let x = max(0, min(bounds.width - vis.width, vis.minX + dx))
        scroll(CGPoint(x: x, y: vis.minY))
    }

    /// Whether start…end about fills the view (as `focus` leaves it).
    func isFocused(on start: Double, _ end: Double) -> Bool {
        let vis = visibleRect
        return time(vis.minX) <= start + 1 && time(vis.maxX) >= end - 1 && time(vis.width) < (end - start) * 1.25
    }

    /// Zooms so start…end fills the view, with a little room on either side.
    func focus(_ start: Double, _ end: Double) {
        let margin = max(2, 0.04 * (end - start))
        zoom(to: Double(visibleRect.width) / (end - start + 2 * margin), anchor: start)
        scroll(CGPoint(x: max(0, x(start - margin)), y: visibleRect.minY))
        needsDisplay = true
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
        // Start with the timeline focused, not a track name field (so Space plays).
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { if let self { self.window?.makeFirstResponder(self) } }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        guard let c = controller else { return }
        let nx = x(c.position)
        guard abs(nx - playheadX) >= 0.5 else { return }
        c.updateActiveSong()   // playing on into the next song makes it active
        setNeedsDisplay(NSRect(x: playheadX - 6, y: 0, width: 12, height: bounds.height))
        setNeedsDisplay(NSRect(x: nx - 6, y: 0, width: 12, height: bounds.height))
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

    private func songColor(_ i: Int, _ song: Session.Song) -> NSColor { TimelineNSView.songColor(i, song) }

    /// A song's colour (by its place; desaturated when it's left out of the album).
    static func songColor(_ i: Int, _ song: Session.Song) -> NSColor {
        // Left out of the album: the same colour, desaturated.
        let hue = (Double(i) * 0.618034).truncatingRemainder(dividingBy: 1)
        return NSColor(hue: hue, saturation: song.share ? 0.45 : 0.1, brightness: 0.85, alpha: 1)
    }

    override func draw(_ dirty: NSRect) {
        guard let c = controller, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let session = c.session
        NSColor.controlBackgroundColor.setFill()
        dirty.fill()

        let t0 = time(dirty.minX), t1 = time(dirty.maxX)

        // Song bands behind the tracks.
        for (i, s) in session.songs.enumerated() where s.end >= t0 && s.start <= t1 {
            let r = NSRect(x: x(s.start), y: tracksTop, width: x(s.end) - x(s.start), height: rulerTop - tracksTop)
            songColor(i, s).withAlphaComponent(s.id == c.activeSongID ? 0.16 : 0.07).setFill()
            r.fill()
        }

        // Track lanes and waveforms.
        let wave = NSColor.systemTeal.withAlphaComponent(0.85)
        let mutedWave = NSColor.systemGray.withAlphaComponent(0.45)
        // Muted but selected: the selected colour, washed out toward grey.
        let mutedSelectedWave = NSColor(name: nil) { a in
            (a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor.systemYellow : .systemOrange)
                .blended(withFraction: 0.6, of: .systemGray)!.withAlphaComponent(0.6)
        }
        let selectedWave = NSColor(name: nil) { a in
            a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .systemYellow : .systemOrange
        }
        for (ti, track) in session.tracks.enumerated() {
            let top = trackTop(ti)
            let lane = NSRect(x: dirty.minX, y: top, width: dirty.width, height: Self.trackHeight)
            guard lane.intersects(dirty) else { continue }
            if c.isSelected(track: track.id) {
                NSColor.controlAccentColor.withAlphaComponent(0.08).setFill()
                lane.fill()
            }
            NSColor.separatorColor.setFill()
            NSRect(x: dirty.minX, y: top + Self.trackHeight - 1, width: dirty.width, height: 1).fill()
            let mid = top + Self.trackHeight / 2, half = Self.trackHeight / 2 - 4
            var rects: [CGRect] = []
            let clipPeaks = c.peaks[track.id] ?? []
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
            // Grey where the track is muted (or silenced by another's solo);
            // bright for the selected track, only inside the song being overridden if there is one.
            let muted = mutedSpans(session, c, track)
            let bright: Range<CGFloat>? = !c.isSelected(track: track.id) ? nil
                : c.editingSongIndex.map { x(session.songs[$0].start)..<x(session.songs[$0].end) } ?? (-CGFloat.infinity..<CGFloat.infinity)
            var groups: [Int: [CGRect]] = [:]   // 0 normal, 1 bright, 2 muted, 3 muted and bright
            for r in rects {
                let k = (muted.contains { $0.contains(r.minX) } ? 2 : 0) + (bright?.contains(r.minX) == true ? 1 : 0)
                groups[k, default: []].append(r)
            }
            for (k, color) in [(0, wave), (1, selectedWave), (2, mutedWave), (3, mutedSelectedWave)] {
                guard let g = groups[k] else { continue }
                ctx.setFillColor(color.cgColor)
                ctx.fill(g)
            }
            drawSongTrack(session, c, ti, track, top, dirty)
        }

        // Song edges across everything.
        for (i, s) in session.songs.enumerated() where s.end >= t0 && s.start <= t1 {
            songColor(i, s).withAlphaComponent(0.6).setFill()
            NSRect(x: x(s.start), y: tracksTop, width: 1, height: rulerTop - tracksTop).fill()
            NSRect(x: x(s.end) - 1, y: tracksTop, width: 1, height: rulerTop - tracksTop).fill()
        }

        // The song whose settings are being changed (Song override) stands out:
        // everything else is washed out, and its edges are drawn strong.
        if let i = c.editingSongIndex {
            let s = session.songs[i], h = rulerTop - tracksTop
            NSColor.windowBackgroundColor.withAlphaComponent(0.6).setFill()
            NSRect(x: dirty.minX, y: tracksTop, width: max(0, x(s.start) - dirty.minX), height: h).fill()
            NSRect(x: x(s.end), y: tracksTop, width: max(0, dirty.maxX - x(s.end)), height: h).fill()
            songColor(i, s).setFill()
            NSRect(x: x(s.start) - 1, y: tracksTop, width: 2, height: h).fill()
            NSRect(x: x(s.end) - 1, y: tracksTop, width: 2, height: h).fill()
        }

        drawRuler(dirty)
        if let sel = c.timeSelection {
            let a = x(sel.lowerBound), b = x(sel.upperBound)
            NSColor.selectedContentBackgroundColor.withAlphaComponent(0.18).setFill()
            NSRect(x: a, y: tracksTop, width: b - a, height: rulerTop - tracksTop).fill()
            NSColor.selectedContentBackgroundColor.setFill()
            NSRect(x: a, y: rulerTop - 6, width: max(1, b - a), height: 6).fill()   // the bar at the bottom
            NSRect(x: a - 0.5, y: tracksTop, width: 1, height: rulerTop - tracksTop).fill()
            NSRect(x: b - 0.5, y: tracksTop, width: 1, height: rulerTop - tracksTop).fill()
        }
        drawSongs(session, c.activeSongID, dirty)

        // The playhead.
        playheadX = x(c.position)
        NSColor.systemRed.setFill()
        // Below the song titles: through the tracks, with a marker on the ruler.
        NSRect(x: playheadX - 0.75, y: lanesTop, width: 1.5, height: rulerTop + Self.rulerHeight - lanesTop).fill()
        let mark = NSBezierPath()
        mark.move(to: CGPoint(x: playheadX - 5, y: rulerTop))
        mark.line(to: CGPoint(x: playheadX + 5, y: rulerTop))
        mark.line(to: CGPoint(x: playheadX, y: rulerTop + 7))
        mark.close()
        mark.fill()
    }

    /// Over a track's lane: where it's trimmed out of songs (washed out), its
    /// level offset in each song, and in song view, the overridden song's trim handles.
    private func drawSongTrack(_ session: Session, _ c: SessionController, _ ti: Int, _ track: Session.Track,
                               _ top: CGFloat, _ dirty: NSRect) {
        let t0 = time(dirty.minX), t1 = time(dirty.maxX)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor]
        for (i, s) in session.songs.enumerated() where s.end >= t0 && s.start <= t1 {
            let r = session.trim(song: i, track: track.id)
            NSColor.windowBackgroundColor.withAlphaComponent(0.75).setFill()
            if r.lowerBound > s.start {
                NSRect(x: x(s.start), y: top, width: x(r.lowerBound) - x(s.start), height: Self.trackHeight - 1).fill()
            }
            if r.upperBound < s.end {
                NSRect(x: x(r.upperBound), y: top, width: x(s.end) - x(r.upperBound), height: Self.trackHeight - 1).fill()
            }
            if let g = s.tracks[track.id]?.gainDB, g != 0, x(s.end) - x(s.start) > 50 {
                NSAttributedString(string: String(format: "%+.1f dB", g), attributes: attrs)
                    .draw(at: NSPoint(x: x(r.lowerBound) + 5, y: top + Self.trackHeight - 16))
            }
            if c.activeIndex == i {   // the active song's trim handles
                NSColor.controlAccentColor.setFill()
                for t in [r.lowerBound, r.upperBound] {
                    let hx = x(t) + (t == r.lowerBound ? 0 : -3)
                    NSBezierPath(roundedRect: NSRect(x: hx, y: top + 6, width: 3, height: Self.trackHeight - 13),
                                 xRadius: 1.5, yRadius: 1.5).fill()
                }
            }
        }
    }


    private func drawRuler(_ dirty: NSRect) {
        let top = rulerTop
        let r = NSRect(x: dirty.minX, y: top, width: dirty.width, height: Self.rulerHeight)
        guard r.intersects(dirty) else { return }
        NSColor.windowBackgroundColor.setFill()
        r.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: dirty.minX, y: top, width: dirty.width, height: 1).fill()
        let steps: [Double] = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600]
        let step = steps.first { $0 * pointsPerSecond >= 70 } ?? 3600
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor]
        var t = floor(time(dirty.minX - 60) / step) * step
        while x(t) < dirty.maxX {
            if t >= 0 {
                NSColor.tertiaryLabelColor.setFill()
                NSRect(x: x(t), y: top + 1, width: 1, height: 6).fill()
                NSAttributedString(string: clock(t), attributes: attrs).draw(at: NSPoint(x: x(t) + 3, y: top + 6))
            }
            t += step
        }
    }

    private func songTitle(_ s: Session.Song) -> NSAttributedString {
        var name = s.name
        if s.nameGuessed { name += " ?" }
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        return NSAttributedString(string: name, attributes: [
            .font: s.nameGuessed ? NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) : font])
    }

    private func songRect(_ s: Session.Song) -> NSRect {
        NSRect(x: x(s.start), y: songTop + 3, width: max(2, x(s.end) - x(s.start)), height: Self.songHeight - 6)
    }

    /// Where a song's name is drawn in its title.
    private func nameRect(_ s: Session.Song) -> NSRect {
        let r = songRect(s), size = songTitle(s).size()
        return NSRect(x: r.minX + 2, y: r.minY, width: min(r.width - 4, size.width + 8), height: Self.lineHeight + 4)
    }

    /// Whether the song is wide enough in the view that its name leaves room
    /// to spare, so double-clicking the name renames it rather than zooming.
    private func nameFits(_ s: Session.Song) -> Bool {
        songRect(s).width - (songTitle(s).size().width + 12) >= 40
    }

    // MARK: renaming a song in place

    private var nameEditor: NSTextField?
    private var renamingID: String?

    /// Edits a song's name in a field over its title; Return or clicking away
    /// renames it, Escape cancels.
    func beginRename(_ id: String) {
        guard let c = controller, let i = c.session.songIndex(id) else { return }
        endRename(save: false)
        let s = c.session.songs[i], r = songRect(s)
        let f = NSTextField(string: s.name)
        f.font = .systemFont(ofSize: 12, weight: .semibold)
        f.frame = NSRect(x: r.minX + 2, y: r.minY + 1, width: max(180, min(r.width - 4, 420)), height: 22)
        f.delegate = self
        addSubview(f)
        window?.makeFirstResponder(f)
        f.currentEditor()?.selectAll(nil)
        nameEditor = f
        renamingID = id
    }

    private func endRename(save: Bool) {
        guard let f = nameEditor, let id = renamingID else { return }
        nameEditor = nil
        renamingID = nil
        let name = f.stringValue
        f.removeFromSuperview()
        window?.makeFirstResponder(self)
        if save { controller?.rename(id, to: name) }
        needsDisplay = true
    }

    func controlTextDidEndEditing(_ obj: Notification) { endRename(save: true) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.cancelOperation(_:)) { endRename(save: false); return true }
        return false
    }

    private func drawSongs(_ session: Session, _ selected: String?, _ dirty: NSRect) {
        let lane = NSRect(x: dirty.minX, y: songTop, width: dirty.width, height: Self.songHeight)
        guard lane.intersects(dirty) else { return }
        NSColor.windowBackgroundColor.blended(withFraction: 0.04, of: .black)?.setFill()
        lane.fill()
        let t0 = time(dirty.minX), t1 = time(dirty.maxX)
        for (i, s) in session.songs.enumerated() where s.end >= t0 && s.start <= t1 {
            let r = songRect(s)
            let path = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
            // With a song active, the others fade back.
            songColor(i, s).withAlphaComponent(s.id == selected ? 1 : 0.62).setFill()
            path.fill()
            if s.id == selected {
                NSColor.controlAccentColor.setStroke()
                path.lineWidth = 2.5
                path.stroke()
            }
            let title = NSMutableAttributedString(attributedString: songTitle(s))
            title.addAttribute(.foregroundColor, value: NSColor.black.withAlphaComponent(0.85),
                               range: NSRange(location: 0, length: title.length))
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            let l = titleLayout(s)
            title.draw(at: l.name)
            drawTitleControls(s, l)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    // MARK: the controls in a song's title

    static let lineHeight: CGFloat = 18
    static let fadeSliderWidth: CGFloat = 54
    static let maxFade = 3.0

    /// Where things go in a song's title, as far as there's room: line one,
    /// the name, Identify, info, the album-export light in the middle and the
    /// length at the right; line two, the fade-in slider at the left, the
    /// fingerprint light in the middle and the fade-out slider at the right.
    private struct TitleLayout {
        var name: NSPoint
        var identify: NSRect?
        var info: NSRect?
        var length: NSRect?
        var share: NSRect?
        var fingerprint: NSRect?
        var fadeIn: NSRect?
        var fadeOut: NSRect?
        var fadeTexts = false
        var lightLabels = false
    }

    private static let smallFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)

    /// Line one: the name, Identify, the song's info (its pop-up), and the
    /// length at the right. Line two: "In [slider] 1.0s" at the left, "Out
    /// [slider] 1.0s" at the right. In the middle, the album-export light
    /// (line one) above the fingerprint light (line two), labelled if
    /// there's room. Each only where there's room.
    private func titleLayout(_ s: Session.Song) -> TitleLayout {
        let r = songRect(s), top = r.minY + 2
        var l = TitleLayout(name: NSPoint(x: r.minX + 6, y: top))
        var x = r.minX + 6 + songTitle(s).size().width + 4
        for path in [\TitleLayout.identify, \TitleLayout.info] where x + 18 <= r.maxX - 4 {
            l[keyPath: path] = NSRect(x: x, y: top, width: 18, height: Self.lineHeight)
            x += 20
        }
        let lengthWidth = NSAttributedString(string: clock(s.length), attributes: [.font: Self.smallFont]).size().width
        if x + 6 + lengthWidth <= r.maxX - 8 {
            l.length = NSRect(x: r.maxX - 8 - lengthWidth, y: top + 3, width: lengthWidth, height: 14)
        }
        let w = Self.fadeSliderWidth, y2 = top + Self.lineHeight + 2
        let textSide = Self.fadeLabelWidth + Self.fadeValueWidth + 8   // "Out" and "3.0s" beside a slider
        var side: CGFloat = 0
        if r.width >= 2 * (w + textSide + 7) + 8 {
            l.fadeTexts = true
            side = w + textSide + 7
            l.fadeIn = NSRect(x: r.minX + 7 + Self.fadeLabelWidth + 4, y: y2, width: w, height: Self.lineHeight)
            l.fadeOut = NSRect(x: r.maxX - 7 - Self.fadeValueWidth - 4 - w, y: y2, width: w, height: Self.lineHeight)
        } else if r.width >= 2 * (w + 7) + 8 {
            side = w + 7
            l.fadeIn = NSRect(x: r.minX + 7, y: y2, width: w, height: Self.lineHeight)
            l.fadeOut = NSRect(x: r.maxX - 7 - w, y: y2, width: w, height: Self.lineHeight)
        }
        // Album export above fingerprint, in the middle: labelled if there's room.
        let line1Left = x + 4, line1Right = (l.length?.minX ?? r.maxX - 4) - 6
        let line2Left = r.minX + 7 + side + 4, line2Right = r.maxX - 7 - side - 4
        for labels in [true, false] {
            let lw: CGFloat = labels ? 31 + Self.lightLabelWidth : 30
            let lx = r.midX - lw / 2
            guard lx >= max(line1Left, line2Left), lx + lw <= min(line1Right, line2Right) else { continue }
            l.share = NSRect(x: lx, y: top, width: lw, height: Self.lineHeight)
            l.fingerprint = NSRect(x: lx, y: y2, width: lw, height: Self.lineHeight)
            l.lightLabels = labels
            break
        }
        return l
    }

    static let lightLabelWidth = NSAttributedString(string: "Fingerprint", attributes: [.font: smallFont]).size().width
    static let fadeLabelWidth = NSAttributedString(string: "Out", attributes: [.font: smallFont]).size().width
    static let fadeValueWidth = NSAttributedString(string: "3.0s", attributes: [.font: smallFont]).size().width

    /// A fade's value at a point along its slider.
    private func fadeValue(at x: CGFloat, in rect: NSRect) -> Double {
        let f = (x - rect.minX - 5.5) / max(1, rect.width - 11)
        return (Double(max(0, min(1, f))) * Self.maxFade * 10).rounded() / 10
    }

    private func drawTitleControls(_ s: Session.Song, _ l: TitleLayout) {
        let ink = NSColor.black.withAlphaComponent(0.8)
        if let rect = l.identify {
            let busy = controller?.identifying != nil
            drawSymbol("waveform.badge.magnifyingglass", in: rect, size: 12,
                       color: busy ? ink.withAlphaComponent(0.3) : ink)
        }
        if let rect = l.info { drawSymbol("info.circle", in: rect, size: 12, color: ink) }
        if let rect = l.length {
            NSAttributedString(string: clock(s.length), attributes: [.font: Self.smallFont, .foregroundColor: ink])
                .draw(at: rect.origin)
        }
        for (rect, on, color) in [(l.share, s.share, NSColor.systemGreen), (l.fingerprint, s.fingerprint, NSColor.systemOrange)] {
            guard let rect else { continue }
            let dot = NSRect(x: rect.minX + 4, y: rect.midY - 3.5, width: 7, height: 7)
            let path = NSBezierPath(ovalIn: dot)
            (on ? color : NSColor.black.withAlphaComponent(0.15)).setFill()
            path.fill()
            NSColor.black.withAlphaComponent(0.45).setStroke()
            path.lineWidth = 0.5
            path.stroke()
            let iconRect = NSRect(x: rect.minX + 13, y: rect.minY, width: 16, height: rect.height)
            let iconInk = ink   // off: only the light goes out
            if rect == l.share {   // a ring in a ring
                let c = NSPoint(x: iconRect.midX, y: iconRect.midY)
                iconInk.setStroke()
                for d: CGFloat in [11.7, 5.2] {
                    let ring = NSBezierPath(ovalIn: NSRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d))
                    ring.lineWidth = 1.3
                    ring.stroke()
                }
            } else {
                drawSymbol("touchid", in: iconRect, size: 14, color: iconInk)
            }
            if l.lightLabels {
                NSAttributedString(string: rect == l.share ? "Include" : "Fingerprint",
                                   attributes: [.font: Self.smallFont, .foregroundColor: iconInk])
                    .draw(at: NSPoint(x: rect.minX + 31, y: rect.midY - 7))
            }
        }
        for (rect, out) in [(l.fadeIn, false), (l.fadeOut, true)] {
            guard let rect else { continue }
            let v = out ? s.fadeOut : s.fadeIn
            drawSlider(in: rect, fraction: min(1, max(0, v / Self.maxFade)))
            guard l.fadeTexts else { continue }
            let attrs: [NSAttributedString.Key: Any] = [.font: Self.smallFont, .foregroundColor: ink]
            let label = NSAttributedString(string: out ? "Out" : "In", attributes: attrs)
            label.draw(at: NSPoint(x: rect.minX - 4 - label.size().width, y: rect.midY - 7))
            NSAttributedString(string: String(format: "%.1fs", v), attributes: attrs)
                .draw(at: NSPoint(x: rect.maxX + 4, y: rect.midY - 7))
        }
    }

    /// A short slider: a track filled to the value, and a round thumb.
    private func drawSlider(in rect: NSRect, fraction f: Double) {
        let y = rect.midY, tx = rect.minX + 5.5 + CGFloat(f) * (rect.width - 11)
        NSColor.black.withAlphaComponent(0.2).setFill()
        NSBezierPath(roundedRect: NSRect(x: rect.minX, y: y - 1.5, width: rect.width, height: 3), xRadius: 1.5, yRadius: 1.5).fill()
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: NSRect(x: rect.minX, y: y - 1.5, width: tx - rect.minX, height: 3), xRadius: 1.5, yRadius: 1.5).fill()
        let thumb = NSBezierPath(ovalIn: NSRect(x: tx - 5.5, y: y - 5.5, width: 11, height: 11))
        NSColor.white.setFill()
        thumb.fill()
        NSColor.black.withAlphaComponent(0.35).setStroke()
        thumb.lineWidth = 0.5
        thumb.stroke()
    }

    private func drawSymbol(_ name: String, in rect: NSRect, size: CGFloat, color: NSColor) {
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
            .applying(.init(paletteColors: [color]))
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return }
        let sz = img.size
        img.draw(in: NSRect(x: rect.midX - sz.width / 2, y: rect.midY - sz.height / 2, width: sz.width, height: sz.height),
                 from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private enum TitleControl { case identify, info, share, fingerprint, fadeIn, fadeOut }

    /// The control in a song's title at a point, if any.
    private func titleControl(at p: NSPoint) -> (id: String, control: TitleControl)? {
        guard let c = controller, p.y >= songTop, p.y < lanesTop else { return nil }
        let t = time(p.x)
        for s in c.session.songs where s.start - 1 <= t && t <= s.end + 1 {
            let l = titleLayout(s)
            for (rect, control) in [(l.identify, TitleControl.identify), (l.info, .info), (l.share, .share), (l.fingerprint, .fingerprint),
                                    (l.fadeIn, .fadeIn), (l.fadeOut, .fadeOut)] {
                // The sliders take clicks a little around them.
                let hit = (control == .fadeIn || control == .fadeOut) ? rect?.insetBy(dx: -4, dy: -2) : rect
                if let hit, hit.contains(p) { return (s.id, control) }
            }
        }
        return nil
    }

    // MARK: pop-ups from a song's title

    private var popover: NSPopover?
    private var popoverClosed: (() -> Void)?

    /// Shows a pop-up below a song's title (from its Identify or info button
    /// when they're showing), replacing any other.
    private func showPopover<Content: View>(_ content: Content, for id: String, from control: KeyPath<TitleLayout, NSRect?> = \.info,
                                    closed: (() -> Void)? = nil) {
        guard let c = controller, let i = c.session.songIndex(id) else { return }
        popover?.close()
        let s = c.session.songs[i], l = titleLayout(s)
        var anchor = l[keyPath: control] ?? songRect(s)
        anchor = anchor.intersection(visibleRect)
        if anchor.isEmpty { anchor = NSRect(x: visibleRect.midX, y: songTop, width: 1, height: Self.songHeight) }
        let host = NSHostingController(rootView: content)
        host.sizingOptions = [.preferredContentSize]
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = host
        p.delegate = self
        popover = p
        popoverClosed = closed
        p.show(relativeTo: anchor, of: self, preferredEdge: .maxY)
    }

    /// Identify's matches, popped up from the song's title; clicking one names the song.
    func showIdentified(_ id: String) {
        guard let c = controller, let r = c.identified?.result, let i = c.session.songIndex(id) else { return }
        let name = c.session.songs[i].name
        showPopover(IdentifyMatches(result: r, current: name) { [weak c, weak self] chosen in
            c?.rename(id, to: chosen)
            self?.popover?.close()
        }, for: id, from: \.identify, closed: { [weak c] in c?.identified = nil })
    }

    func popoverDidClose(_ notification: Notification) {
        let closed = popoverClosed
        popoverClosed = nil
        popover = nil
        closed?()
        window?.makeKey()   // the pop-up may have taken the keys
    }

    /// Closes a song's pop-up, if one's showing (for Esc).
    func closePopover() -> Bool {
        guard let p = popover, p.isShown else { return false }
        p.close()
        return true
    }

    /// Where a track is muted, in x: everywhere if another track is soloed;
    /// else by song (its mute in each song's span, or the session's).
    private func mutedSpans(_ session: Session, _ c: SessionController, _ track: Session.Track) -> [Range<CGFloat>] {
        if !c.soloed.isEmpty && !c.soloed.contains(track.id) { return [-CGFloat.infinity..<CGFloat.infinity] }
        if session.songs.isEmpty { return track.mix.mute ? [-CGFloat.infinity..<CGFloat.infinity] : [] }
        return zip(session.songs, session.songSpans(duration: duration)).compactMap { song, span in
            (song.tracks[track.id]?.mute ?? track.mix.mute) ? x(span.lowerBound)..<x(span.upperBound) : nil
        }
    }

    // MARK: mouse

    private func edge(at p: NSPoint) -> (String, Bool)? {
        guard let c = controller, p.y >= songTop, p.y < lanesTop else { return nil }
        var best: (String, Bool, CGFloat)?
        for s in c.session.songs {
            for (isStart, t) in [(true, s.start), (false, s.end)] {
                // Where a song starts as the one before ends, the side clicked
                // decides: just after it, the start; just before, the end.
                let d = abs(x(t) - p.x) - ((isStart ? p.x >= x(t) : p.x < x(t)) ? 0.5 : 0)
                if d <= Self.edgeSlop && d < (best?.2 ?? .infinity) { best = (s.id, isStart, d) }
            }
        }
        return best.map { ($0.0, $0.1) }
    }

    /// The active song's trim handle under the point: (track id, isStart).
    private func trimHandle(at p: NSPoint) -> (String, Bool)? {
        guard let c = controller, let i = c.activeIndex, p.y >= lanesTop, p.y < rulerTop else { return nil }
        guard let ti = trackIndex(at: p.y) else { return nil }
        let id = c.session.tracks[ti].id
        let r = c.session.trim(song: i, track: id)
        let ds = abs(x(r.lowerBound) - p.x), de = abs(x(r.upperBound) - p.x)
        guard min(ds, de) <= Self.edgeSlop + 2 else { return nil }
        return (id, ds <= de)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for a in trackingAreas { removeTrackingArea(a) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        (edge(at: p) != nil || trimHandle(at: p) != nil ? NSCursor.resizeLeftRight : NSCursor.arrow).set()
    }

    override func mouseDown(with event: NSEvent) {
        guard let c = controller else { return }
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        let t = max(0, min(duration, time(p.x)))
        // Below the tracks: deselects the track (the playhead still moves).
        if p.y >= trackTop(c.session.tracks.count) { c.selectTrack(nil) }
        if p.y >= songTop && p.y < lanesTop {
            if let (id, control) = titleControl(at: p), let i = c.session.songIndex(id) {
                let song = c.session.songs[i]
                drag = .none
                switch control {
                case .identify:   // the matches pop up from it (showIdentified)
                    c.identifySong(id)
                case .info:
                    showPopover(SongInfoView(controller: c, document: c.document, songID: id), for: id)
                case .share: c.setShare(id, !song.share)
                case .fingerprint: c.setFingerprint(id, !song.fingerprint)
                case .fadeIn, .fadeOut:
                    let out = control == .fadeOut
                    if event.clickCount == 2 {   // back to the default, 1 s
                        c.modify(out ? "Reset Fade Out" : "Reset Fade In") { s in
                            if out { s.songs[i].fadeOut = 1 } else { s.songs[i].fadeIn = 1 }
                        }
                    } else if let rect = out ? titleLayout(song).fadeOut : titleLayout(song).fadeIn {
                        c.beginContinuousEdit()   // jumps to the click, then follows the drag
                        let v = fadeValue(at: p.x, in: rect)
                        c.update { s in if out { s.songs[i].fadeOut = v } else { s.songs[i].fadeIn = v } }
                        drag = .fade(id: id, out: out)
                    }
                }
            } else if let (id, isStart) = edge(at: p) {
                c.beginContinuousEdit()
                drag = .edge(id: id, isStart: isStart)
            } else if let i = c.session.songIndex(at: t) {
                let song = c.session.songs[i]
                if event.clickCount == 2 && nameRect(song).contains(p) && nameFits(song) {
                    beginRename(song.id)             // double-click a song's name to rename it
                    drag = .none
                } else if event.clickCount == 2 {
                    drag = .none                     // the first click did it all
                } else {
                    drag = .pan(startX: event.locationInWindow.x, startScroll: visibleRect.minX,
                                song: song.id, moved: false)
                }
            } else {
                drag = .pan(startX: event.locationInWindow.x, startScroll: visibleRect.minX,
                            song: nil, moved: false)
            }
        } else if let si = c.activeIndex {
            // In the active song: a trim handle, else the playhead moves.
            if let (tid, isStart) = trimHandle(at: p) {
                let song = c.session.songs[si].id
                c.beginContinuousEdit()
                drag = .trim(song: song, track: tid, isStart: isStart)
            } else {
                drag = .select(anchor: t, startX: p.x, moved: false)
            }
        } else {
            drag = .select(anchor: t, startX: p.x, moved: false)
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let c = controller else { return }
        if case .pan(let startX, let startScroll, let song, var moved) = drag {
            let dx = event.locationInWindow.x - startX
            if abs(dx) > 3 { moved = true }
            if moved {
                let vis = visibleRect
                scroll(CGPoint(x: max(0, min(bounds.width - vis.width, startScroll - dx)), y: vis.minY))
            }
            drag = .pan(startX: startX, startScroll: startScroll, song: song, moved: moved)
            return
        }
        if case .fade(let id, let out) = drag {
            guard let i = c.session.songIndex(id),
                  let rect = out ? titleLayout(c.session.songs[i]).fadeOut : titleLayout(c.session.songs[i]).fadeIn
            else { return }
            let v = fadeValue(at: convert(event.locationInWindow, from: nil).x, in: rect)
            c.update { s in if out { s.songs[i].fadeOut = v } else { s.songs[i].fadeIn = v } }
            needsDisplay = true
            return
        }
        autoscroll(with: event)
        let p = convert(event.locationInWindow, from: nil)
        let t = max(0, min(duration, time(p.x)))
        switch drag {
        case .none: return
        case .select(let anchor, let startX, var moved):
            if abs(p.x - startX) > 3 { moved = true }
            if moved { c.timeSelection = min(anchor, t)..<max(anchor, t) }
            drag = .select(anchor: anchor, startX: startX, moved: moved)
        case .pan, .fade: return
        case .trim(let song, let track, let isStart):
            c.update { s in   // a stereo pair's halves are trimmed together
                let ti = s.tracks.firstIndex { $0.id == track }
                let pair = [track] + (ti.flatMap { s.partner($0) }.map { [s.tracks[$0].id] } ?? [])
                for id in pair { s.setTrim(song: song, track: id, isStart: isStart, to: t) }
            }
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
        case .select(let anchor, _, let moved):
            if !moved {   // a click: the playhead goes there, and the selection goes away
                c.timeSelection = nil
                c.seek(to: anchor)
            } else if let s = c.timeSelection, s.upperBound - s.lowerBound < 0.05 {
                c.timeSelection = nil
            }
        case .edge: c.endContinuousEdit("Move Song Edge")
        case .fade(_, let out): c.endContinuousEdit(out ? "Change Fade Out" : "Change Fade In")
        case .trim(_, let track, let isStart):
            let name = c.session.tracks.first { $0.id == track }?.name ?? "Track"
            c.endContinuousEdit(isStart ? "Trim \(name) Start" : "Trim \(name) End")
        case .pan(_, _, let song, let moved):
            guard !moved else { break }
            // Clicking a title moves the playhead to the song's start (making it
            // active); a song that wasn't active is zoomed to as well.
            if let song { if song == c.activeSongID { c.goToSong(song) } else { c.zoomToSong(song) } }
        }
        drag = .none
        needsDisplay = true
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
        // The track headers follow the vertical scroll.
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView,
                                               queue: .main) { [weak controller, weak scroll] _ in
            MainActor.assumeIsolated {
                if let y = scroll?.contentView.bounds.minY { controller?.setScrollY(y) }
                (scroll?.documentView as? TimelineNSView)?.reportSpan()
                (scroll?.documentView as? TimelineNSView)?.needsDisplay = true   // the song lane and ruler stay put
            }
        }
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: scroll,
                                               queue: .main) { [weak view] _ in
            MainActor.assumeIsolated { view?.updateSize(); view?.reportSpan() }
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
    }
}
