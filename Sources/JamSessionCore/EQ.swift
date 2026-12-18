import Accelerate
import AVFoundation

/// One band of a track's advanced (parametric) EQ.
public struct EQBand: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case lowCut = "low_cut", lowShelf = "low_shelf", bell, highShelf = "high_shelf", highCut = "high_cut"

        public var title: String {
            switch self {
            case .lowCut: "Low Cut"
            case .lowShelf: "Low Shelf"
            case .bell: "Bell"
            case .highShelf: "High Shelf"
            case .highCut: "High Cut"
            }
        }
        /// Cuts have no gain: they take away everything beyond their frequency (12 dB an octave).
        public var hasGain: Bool { self != .lowCut && self != .highCut }
        public var hasWidth: Bool { self == .bell }
    }

    public var kind: Kind
    public var frequency: Float        // Hz
    public var gainDB: Float = 0       // ±18
    public var width: Float = 1        // octaves (bells), 0.05...4
    public var on = true

    public init(_ kind: Kind, _ frequency: Float, gainDB: Float = 0, width: Float = 1, on: Bool = true) {
        self.kind = kind; self.frequency = frequency; self.gainDB = gainDB; self.width = width; self.on = on
    }

    enum CodingKeys: String, CodingKey { case kind, frequency, gainDB = "gain_db", width, on }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(Kind.self, forKey: .kind)
        frequency = try c.decode(Float.self, forKey: .frequency)
        gainDB = try c.decodeIfPresent(Float.self, forKey: .gainDB) ?? 0
        width = try c.decodeIfPresent(Float.self, forKey: .width) ?? 1
        on = try c.decodeIfPresent(Bool.self, forKey: .on) ?? true
    }
}

/// The advanced EQ: eight bands (a low cut, a low shelf, four bells, a high
/// shelf and a high cut), on Apple's EQ unit like the simple one.
public enum ParametricEQ {
    public static let defaults: [EQBand] = [
        EQBand(.lowCut, 40, on: false),
        EQBand(.lowShelf, 100),
        EQBand(.bell, 250),
        EQBand(.bell, 800),
        EQBand(.bell, 2500),
        EQBand(.bell, 6000),
        EQBand(.highShelf, 10000),
        EQBand(.highCut, 16000, on: false),
    ]
    public static let frequencies: ClosedRange<Float> = 20...20000
    public static let gains: ClosedRange<Float> = -18...18
    public static let widths: ClosedRange<Float> = 0.1...4

    /// Sets an EQ unit band to an advanced band.
    static func configure(_ b: AVAudioUnitEQFilterParameters, _ band: EQBand?) {
        // Only what changed: setting a filter resets it, which can click.
        guard let band, band.on else { if !b.bypass { b.bypass = true }; return }
        let type: AVAudioUnitEQFilterType = switch band.kind {
            case .lowCut: .highPass
            case .lowShelf: .lowShelf
            case .bell: .parametric
            case .highShelf: .highShelf
            case .highCut: .lowPass
        }
        let f = max(frequencies.lowerBound, min(frequencies.upperBound, band.frequency))
        let g = band.kind.hasGain ? max(gains.lowerBound, min(gains.upperBound, band.gainDB)) : 0
        let w = max(widths.lowerBound, min(widths.upperBound, band.width))
        if b.filterType != type { b.filterType = type }
        if b.frequency != f { b.frequency = f }
        if b.gain != g { b.gain = g }
        if b.bandwidth != w { b.bandwidth = w }
        if b.bypass { b.bypass = false }
    }

    /// The bands' combined response (dB) at frequency f: drawn under the
    /// graph. The usual biquad shapes (RBJ's cookbook): shelves of slope 1,
    /// cuts of Q 0.71, bells by bandwidth, as Apple's EQ unit makes them.
    public static func response(_ bands: [EQBand], at f: Double, sampleRate: Double = 48000) -> Double {
        bands.reduce(0) { $0 + response($1, at: f, sampleRate: sampleRate) }
    }

    public static func response(_ band: EQBand, at f: Double, sampleRate: Double = 48000) -> Double {
        guard band.on else { return 0 }
        let f0 = min(Double(band.frequency), sampleRate * 0.49)
        let w0 = 2 * Double.pi * f0 / sampleRate, cw = cos(w0), sw = sin(w0)
        let A = pow(10, Double(band.kind.hasGain ? band.gainDB : 0) / 40)
        let b: (Double, Double, Double), a: (Double, Double, Double)
        switch band.kind {
        case .bell:
            let alpha = sw * sinh(log(2) / 2 * Double(band.width) * w0 / sw)
            b = (1 + alpha * A, -2 * cw, 1 - alpha * A)
            a = (1 + alpha / A, -2 * cw, 1 - alpha / A)
        case .lowShelf, .highShelf:
            let alpha = sw / 2 * sqrt(2.0), s = 2 * sqrt(A) * alpha
            if band.kind == .lowShelf {
                b = (A * ((A + 1) - (A - 1) * cw + s), 2 * A * ((A - 1) - (A + 1) * cw), A * ((A + 1) - (A - 1) * cw - s))
                a = ((A + 1) + (A - 1) * cw + s, -2 * ((A - 1) + (A + 1) * cw), (A + 1) + (A - 1) * cw - s)
            } else {
                b = (A * ((A + 1) + (A - 1) * cw + s), -2 * A * ((A - 1) + (A + 1) * cw), A * ((A + 1) + (A - 1) * cw - s))
                a = ((A + 1) - (A - 1) * cw + s, 2 * ((A - 1) - (A + 1) * cw), (A + 1) - (A - 1) * cw - s)
            }
        case .lowCut, .highCut:
            let alpha = sw / (2 * 0.7071)
            b = band.kind == .lowCut ? ((1 + cw) / 2, -(1 + cw), (1 + cw) / 2) : ((1 - cw) / 2, 1 - cw, (1 - cw) / 2)
            a = (1 + alpha, -2 * cw, 1 - alpha)
        }
        // |H(e^jw)| at w
        let w = 2 * Double.pi * f / sampleRate
        func mag(_ c: (Double, Double, Double)) -> Double {
            let re = c.0 + c.1 * cos(w) + c.2 * cos(2 * w), im = -(c.1 * sin(w) + c.2 * sin(2 * w))
            return sqrt(re * re + im * im)
        }
        return 20 * log10(max(1e-9, mag(b) / max(1e-12, mag(a))))
    }
}

/// A live spectrum of one track, before and after its EQ, from taps on the
/// playing engine: `bins` log-spaced bands from 20 Hz to 20 kHz, in dBFS,
/// smoothed (quick to rise, slower to fall), and each side's peaks, which
/// fall slowly (so bursts like cymbal crashes show).
public final class Spectrum: @unchecked Sendable {
    public static let bins = 160
    public static let floorDB: Float = -100

    private let lock = NSLock()
    private var levels = [[Float]](repeating: [Float](repeating: floorDB, count: bins), count: 2)
    private var peaks = [[Float]](repeating: [Float](repeating: floorDB, count: bins), count: 2)
    let sides = [SpectrumAnalyser(), SpectrumAnalyser()]   // each fed by one tap (thread)

    /// (before the EQ, after it), each `bins` values.
    public func snapshot() -> (pre: [Float], post: [Float]) { lock.withLock { (levels[0], levels[1]) } }

    /// The peaks (before the EQ, after it).
    public func peakSnapshot() -> (pre: [Float], post: [Float]) { lock.withLock { (peaks[0], peaks[1]) } }

    /// The frequency at the middle of display bin i.
    public static func frequency(_ i: Int) -> Double { 20 * pow(1000, (Double(i) + 0.5) / Double(bins)) }

    func add(_ buffer: AVAudioPCMBuffer, side k: Int) {
        sides[k].add(buffer) { db in
            lock.withLock {
                for i in 0..<Self.bins {
                    let old = levels[k][i]
                    levels[k][i] = db[i] > old ? db[i] : max(db[i], old - 1.5)   // falls 1.5 dB a frame
                    peaks[k][i] = max(db[i], peaks[k][i] - 0.15)                  // about 3 dB a second
                }
            }
        }
    }
}

/// Turns one stream of buffers into log-spaced spectra (4096-point FFTs of
/// half-overlapping Hann-windowed frames). Used from one thread at a time.
final class SpectrumAnalyser: @unchecked Sendable {
    static let size = 4096
    private let fft = vDSP.FFT(log2n: vDSP_Length(12), radix: .radix2, ofType: DSPSplitComplex.self)!
    private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
    private var edges: [Int] = []       // FFT bin where each display bin starts
    private var sampleRate: Double = 0
    private var buffer: [Float] = []

    func add(_ b: AVAudioPCMBuffer, _ result: ([Float]) -> Void) {
        guard let data = b.floatChannelData else { return }
        buffer.append(contentsOf: UnsafeBufferPointer(start: data[0], count: Int(b.frameLength)))
        if sampleRate != b.format.sampleRate { setUp(b.format.sampleRate) }
        while buffer.count >= Self.size {
            result(analyse(Array(buffer.prefix(Self.size))))
            buffer.removeFirst(Self.size / 2)
        }
    }

    private func setUp(_ rate: Double) {
        sampleRate = rate
        edges = (0...Spectrum.bins).map { i in
            let f = 20 * pow(1000, Double(i) / Double(Spectrum.bins))
            return max(1, min(Self.size / 2 - 1, Int((f / rate * Double(Self.size)).rounded())))
        }
    }

    private func analyse(_ frame: [Float]) -> [Float] {
        let windowed = vDSP.multiply(frame, window)
        var re = [Float](repeating: 0, count: Self.size / 2), im = re
        var power = [Float](repeating: 0, count: Self.size / 2)
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBytes { raw in
                    vDSP.convert(interleavedComplexVector: Array(raw.bindMemory(to: DSPComplex.self)), toSplitComplexVector: &split)
                }
                fft.forward(input: split, output: &split)
                vDSP.squareMagnitudes(split, result: &power)
            }
        }
        // A full-scale sine comes out at 0 dBFS: vDSP's forward FFT is scaled
        // by 2, and the Hann window halves the peak, so |X| = size/2.
        let ref = 10 * log10(Float(Self.size / 2) * Float(Self.size / 2))
        return (0..<Spectrum.bins).map { i in
            let lo = edges[i], hi = max(lo + 1, edges[i + 1])
            var peak: Float = 0
            for j in lo..<min(hi, power.count) { peak = max(peak, power[j]) }
            return max(Spectrum.floorDB, 10 * log10(max(1e-12, peak)) - ref)
        }
    }
}

extension MixGraph {
    /// Starts a live spectrum of track i (before and after its EQ), while playing.
    public func startSpectrum(track i: Int) -> Spectrum? {
        guard tracks.indices.contains(i) else { return nil }
        let t = tracks[i], s = Spectrum()
        stopSpectrum(track: i)
        t.player.installTap(onBus: 0, bufferSize: 2048, format: nil) { buf, _ in s.add(buf, side: 0) }
        t.eq.installTap(onBus: 0, bufferSize: 2048, format: nil) { buf, _ in s.add(buf, side: 1) }
        return s
    }

    public func stopSpectrum(track i: Int) {
        guard tracks.indices.contains(i) else { return }
        tracks[i].player.removeTap(onBus: 0)
        tracks[i].eq.removeTap(onBus: 0)
    }
}
