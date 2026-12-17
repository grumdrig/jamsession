import Accelerate
import Foundation

/// Song "soundprints" (ported from musicbiz's soundprint.py): chroma (12
/// pitch-class) profiles over time, compared with dynamic time warping so
/// different performances of a song match despite tempo drift and different
/// mixes. A soundprint is 12 rows by n columns (about 0.93 s each), stored
/// column-major here: `values[col * 12 + pitch]`.
public struct Soundprint: Sendable {
    public var columns: Int
    public var values: [Float]      // columns × 12, each column's 12 values together

    public init(columns: Int, values: [Float]) {
        self.columns = columns
        self.values = values
    }

    public static let sampleRate = 11025.0
    static let nFFT = 4096, hop = 1024, block = 10

    // The FFT bins from 60 Hz to 2100 Hz, and each one's pitch class (C = 0).
    static let bins: [(bin: Int, pitch: Int)] = (0...nFFT / 2).compactMap { k in
        let f = Double(k) * sampleRate / Double(nFFT)
        guard f >= 60, f <= 2100 else { return nil }
        let pc = (Int((12 * log2(f / 440)).rounded(.toNearestOrEven)) + 9) % 12
        return (k, (pc + 12) % 12)
    }
    // numpy's hanning: symmetric.
    static let window: [Double] = (0..<nFFT).map { 0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(nFFT - 1)) }

    /// Mono audio at 11025 Hz → unit-length chroma columns.
    public static func chroma(_ x: [Float]) -> Soundprint {
        let n = x.count >= nFFT ? 1 + (x.count - nFFT) / hop : 0
        guard n >= block else { return Soundprint(columns: 0, values: []) }
        let log2n = vDSP_Length(12)   // 4096
        guard let setup = vDSP_create_fftsetupD(log2n, FFTRadix(kFFTRadix2)) else { return Soundprint(columns: 0, values: []) }
        defer { vDSP_destroy_fftsetupD(setup) }
        let half = nFFT / 2
        var frame = [Double](repeating: 0, count: nFFT)
        var re = [Double](repeating: 0, count: half), im = [Double](repeating: 0, count: half)
        var raw = [Double](repeating: 0, count: n * 12)
        for f in 0..<n {
            let s = f * hop
            for i in 0..<nFFT { frame[i] = Double(x[s + i]) * window[i] }
            re.withUnsafeMutableBufferPointer { rp in
                im.withUnsafeMutableBufferPointer { ip in
                    var split = DSPDoubleSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    frame.withUnsafeBufferPointer { fp in
                        fp.baseAddress!.withMemoryRebound(to: DSPDoubleComplex.self, capacity: half) {
                            vDSP_ctozD($0, 2, &split, 1, vDSP_Length(half))
                        }
                    }
                    vDSP_fft_zripD(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                }
            }
            // vDSP's real FFT comes out doubled; bin 0 and Nyquist are packed in re[0], im[0].
            for (k, pc) in bins {
                let mag: Double
                if k == 0 { mag = abs(re[0]) / 2 } else if k == half { mag = abs(im[0]) / 2 } else {
                    mag = (re[k] * re[k] + im[k] * im[k]).squareRoot() / 2
                }
                raw[f * 12 + pc] += mag
            }
        }
        let cols = n / block
        var out = [Float](repeating: 0, count: cols * 12)
        for c in 0..<cols {
            var col = [Double](repeating: 0, count: 12)
            for b in 0..<block {
                for p in 0..<12 { col[p] += log1p(100 * raw[(c * block + b) * 12 + p] / Double(nFFT)) }
            }
            for p in 0..<12 { col[p] /= Double(block) }
            let norm = col.reduce(0) { $0 + $1 * $1 }.squareRoot() + 1e-9
            for p in 0..<12 { out[c * 12 + p] = Float(col[p] / norm) }
        }
        return Soundprint(columns: cols, values: out)
    }

    /// To 11025 Hz: averaging blocks for whole multiples (44100), else linear.
    public static func resample(_ x: [Float], from sr: Double) -> [Float] {
        if sr == sampleRate { return x }
        let ratio = sr / sampleRate
        if ratio == ratio.rounded() {
            let f = Int(ratio), n = x.count / f
            var out = [Float](repeating: 0, count: n)
            for i in 0..<n {
                var s: Float = 0
                for j in 0..<f { s += x[i * f + j] }
                out[i] = s / Float(f)
            }
            return out
        }
        let n = Int((Double(x.count) / sr * sampleRate).rounded(.up))
        return (0..<n).map { i in
            let t = Double(i) * ratio
            let a = Int(t), frac = Float(t - Double(a))
            guard a + 1 < x.count else { return x[min(a, x.count - 1)] }
            return x[a] + (x[a + 1] - x[a]) * frac
        }
    }

    /// Centred (only relative note strengths count) and re-normalised, for comparing.
    public func prepared() -> Soundprint {
        var v = values
        for c in 0..<columns {
            let s = c * 12
            var mean: Float = 0
            for p in 0..<12 { mean += v[s + p] }
            mean /= 12
            var norm: Float = 0
            for p in 0..<12 { v[s + p] -= mean; norm += v[s + p] * v[s + p] }
            norm = norm.squareRoot() + 1e-9
            for p in 0..<12 { v[s + p] /= norm }
        }
        return Soundprint(columns: columns, values: v)
    }

    /// Length-normalised DTW cost between prepared soundprints (lower = more
    /// alike). Steps (1,1), (1,2), (2,1) keep the tempo ratio within 0.5…2.
    public static func dtwCost(_ a: Soundprint, _ b: Soundprint) -> Double {
        let n = a.columns, m = b.columns
        guard n >= 4, m >= 4, max(n, m) <= 2 * min(n, m) else { return .infinity }
        // c = 1 − AᵀB: (n × 12) · (12 × m), from the column-major values.
        var dots = [Float](repeating: 0, count: n * m)
        var bT = [Float](repeating: 0, count: 12 * m)   // 12 × m, row-major
        for j in 0..<m { for p in 0..<12 { bT[p * m + j] = b.values[j * 12 + p] } }
        vDSP_mmul(a.values, 1, bT, 1, &dots, 1, vDSP_Length(n), vDSP_Length(m), 12)
        let inf = Float.infinity
        var prev2 = [Float](repeating: inf, count: m), prev1 = [Float](repeating: inf, count: m)
        var cur = [Float](repeating: inf, count: m)
        prev1[0] = 1 - dots[0]
        for i in 1..<n {
            let row = i * m
            for j in 0..<m {
                let d11 = j >= 1 ? prev1[j - 1] : inf
                let d12 = j >= 2 ? prev1[j - 2] : inf
                let d21 = j >= 1 ? prev2[j - 1] : inf
                cur[j] = (1 - dots[row + j]) + min(d11, min(d12, d21))
            }
            swap(&prev2, &prev1)
            swap(&prev1, &cur)
        }
        return Double(prev1[m - 1] / Float(n + m))
    }
}
