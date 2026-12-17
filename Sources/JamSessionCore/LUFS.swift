import AVFoundation
import Foundation

/// Integrated loudness (ITU-R BS.1770-4 / EBU R128), in LUFS: how loud a
/// song sounds overall, as streaming services measure it to play songs at
/// the same volume. K-weighting (a high shelf, then a high pass), mean
/// square over 400 ms blocks overlapping by 75%, an absolute gate at
/// −70 LUFS, then a relative gate 10 LU below the gated mean.
public struct LUFS: Sendable {
    /// One biquad: y = b0 x + b1 x1 + b2 x2 − a1 y1 − a2 y2.
    struct Biquad {
        var b0, b1, b2, a1, a2: Double
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0

        mutating func run(_ x: Double) -> Double {
            let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
            x2 = x1; x1 = x; y2 = y1; y1 = y
            return y
        }

        /// The BS.1770 filters for any sample rate (as libebur128 derives them).
        static func kWeighting(sampleRate fs: Double) -> [Biquad] {
            var k = tan(.pi * 1681.974450955533 / fs)
            let q1 = 0.7071752369554196, vh = pow(10, 3.999843853973347 / 20), vb = pow(vh, 0.4996667741545416)
            var a0 = 1 + k / q1 + k * k
            let shelf = Biquad(b0: (vh + vb * k / q1 + k * k) / a0, b1: 2 * (k * k - vh) / a0,
                               b2: (vh - vb * k / q1 + k * k) / a0, a1: 2 * (k * k - 1) / a0,
                               a2: (1 - k / q1 + k * k) / a0)
            k = tan(.pi * 38.13547087602444 / fs)
            let q2 = 0.5003270373238773
            a0 = 1 + k / q2 + k * k
            let highPass = Biquad(b0: 1, b1: -2, b2: 1, a1: 2 * (k * k - 1) / a0, a2: (1 - k / q2 + k * k) / a0)
            return [shelf, highPass]
        }
    }

    /// The integrated loudness of an audio file; −∞ if it's silent.
    public static func integrated(_ url: URL) throws -> Double {
        let file = try AVAudioFile(forReading: url)
        let sr = file.processingFormat.sampleRate
        let channels = Int(file.processingFormat.channelCount)
        var filters = (0..<channels).map { _ in Biquad.kWeighting(sampleRate: sr) }
        // Mean square per 100 ms step; a block is four steps.
        let step = Int((sr / 10).rounded())
        var steps: [Double] = []
        var sum = 0.0, count = 0
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65536)!
        while file.framePosition < file.length {
            try file.read(into: buffer)
            let n = Int(buffer.frameLength)
            if n == 0 { break }
            guard let data = buffer.floatChannelData else { break }
            for i in 0..<n {
                var s = 0.0
                for c in 0..<channels {   // left and right weigh 1 (BS.1770 for stereo)
                    var x = Double(data[c][i])
                    x = filters[c][0].run(x)
                    x = filters[c][1].run(x)
                    s += x * x
                }
                sum += s
                count += 1
                if count == step { steps.append(sum / Double(step)); sum = 0; count = 0 }
            }
        }
        return gated(steps: steps)
    }

    /// Gated loudness from per-100 ms mean squares (summed over channels).
    static func gated(steps: [Double]) -> Double {
        guard steps.count >= 4 else { return -.infinity }
        let blocks = (0...(steps.count - 4)).map { i in (steps[i] + steps[i + 1] + steps[i + 2] + steps[i + 3]) / 4 }
        func loudness(_ ms: Double) -> Double { -0.691 + 10 * log10(ms) }
        func mean(_ xs: [Double]) -> Double { xs.reduce(0, +) / Double(xs.count) }
        let absolute = blocks.filter { loudness($0) > -70 }
        guard !absolute.isEmpty else { return -.infinity }
        let threshold = loudness(mean(absolute)) - 10
        let relative = absolute.filter { loudness($0) > threshold }
        return relative.isEmpty ? -.infinity : loudness(mean(relative))
    }
}
