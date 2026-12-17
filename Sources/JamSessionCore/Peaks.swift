import Accelerate
import AVFoundation
import CryptoKit

/// A track's waveform overview: the peak level of each 1/100 s, with coarser
/// levels (each the max of two below) for drawing zoomed out. Cached per audio
/// file in ~/Library/Caches/JamSession/peaks.
public struct Peaks: Sendable {
    public static let perSecond = 100.0

    public let sampleRate: Double
    public let blockFrames: Int
    /// levels[0]: one value per block; levels[k]: one per 2^k blocks.
    /// Values are companded: amplitude = (v / 255)^2.
    let levels: [[UInt8]]

    public var count: Int { levels[0].count }
    public var duration: Double { Double(count * blockFrames) / sampleRate }

    init(sampleRate: Double, blockFrames: Int, values: [UInt8]) {
        self.sampleRate = sampleRate
        self.blockFrames = blockFrames
        var levels = [values]
        while let last = levels.last, last.count > 1 {
            levels.append(stride(from: 0, to: last.count, by: 2).map {
                $0 + 1 < last.count ? max(last[$0], last[$0 + 1]) : last[$0]
            })
        }
        self.levels = levels
    }

    static func compand(_ a: Float) -> UInt8 { UInt8(max(0, min(255, (sqrtf(a) * 255).rounded()))) }
    static func expand(_ v: UInt8) -> Float { let x = Float(v) / 255; return x * x }

    /// The highest amplitude (0…1) between two times in the file.
    public func maxAmplitude(from t0: Double, to t1: Double) -> Float {
        let perBlock = sampleRate / Double(blockFrames)
        var a = Int(t0 * perBlock), b = Int((t1 * perBlock).rounded(.up))
        a = max(0, a); b = min(count, max(b, a + 1))
        guard a < b else { return 0 }
        // The coarsest level that still has a few values in the range.
        var k = 0
        while k + 1 < levels.count && (b - a) >> (k + 1) >= 2 { k += 1 }
        let lv = levels[k]
        var m: UInt8 = 0
        var i = a >> k
        let end = min(lv.count, ((b - 1) >> k) + 1)
        while i < end { m = max(m, lv[i]); i += 1 }
        return Self.expand(m)
    }

    // MARK: computing and caching

    public static func load(_ url: URL) throws -> Peaks {
        let cache = try cacheURL(for: url)
        if let p = read(cache) { return p }
        let p = try compute(url)
        try? FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? p.data().write(to: cache, options: .atomic)
        return p
    }

    /// Caches peaks worked out elsewhere (from the WAV a FLAC was made from) for `url`.
    public static func store(_ p: Peaks, for url: URL) throws {
        let cache = try cacheURL(for: url)
        try FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try p.data().write(to: cache, options: .atomic)
    }

    public static func compute(_ url: URL) throws -> Peaks {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let sr = file.fileFormat.sampleRate
        let block = max(1, Int(sr / perSecond))
        let chunkBlocks = 4096
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                      frameCapacity: AVAudioFrameCount(block * chunkBlocks))!
        var values: [UInt8] = []
        values.reserveCapacity(Int(file.length) / block + 1)
        while file.framePosition < file.length {
            try file.read(into: buffer)
            let n = Int(buffer.frameLength)
            if n == 0 { break }
            let channels = Int(buffer.format.channelCount)
            var i = 0
            while i < n {
                let len = min(block, n - i)
                var m: Float = 0
                for c in 0..<channels {
                    var cm: Float = 0
                    vDSP_maxmgv(buffer.floatChannelData![c] + i, 1, &cm, vDSP_Length(len))
                    m = max(m, cm)
                }
                values.append(compand(m))
                i += len
            }
        }
        return Peaks(sampleRate: sr, blockFrames: block, values: values)
    }

    static func cacheURL(for url: URL, kind: String = "peaks") throws -> URL {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(url.resolvingSymlinksInPath().path)|\(size)|\(mtime)"
        let hash = SHA256.hash(data: Data(key.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "JamSession/\(kind)/\(hash).\(kind)")
    }

    static let magic = Data("JSPEAKS1".utf8)

    func data() -> Data {
        var d = Self.magic
        withUnsafeBytes(of: sampleRate) { d.append(contentsOf: $0) }
        withUnsafeBytes(of: Int64(blockFrames)) { d.append(contentsOf: $0) }
        d.append(contentsOf: levels[0])
        return d
    }

    static func read(_ url: URL) -> Peaks? {
        guard let d = try? Data(contentsOf: url), d.count >= 24, d.prefix(8) == magic else { return nil }
        let sr = d.subdata(in: 8..<16).withUnsafeBytes { $0.loadUnaligned(as: Double.self) }
        let block = d.subdata(in: 16..<24).withUnsafeBytes { $0.loadUnaligned(as: Int64.self) }
        return Peaks(sampleRate: sr, blockFrames: Int(block), values: [UInt8](d.dropFirst(24)))
    }
}
