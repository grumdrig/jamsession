import Compression
import Foundation

/// NumPy's .npz files (a zip of .npy arrays), as musicbiz's song library
/// stores soundprints: enough to read and write strings and float16/float32
/// arrays. Reads stored or deflated entries (numpy's savez_compressed
/// deflates); writes stored ones, which numpy reads just the same.
public enum NPZ {
    public enum Value: Equatable, Sendable {
        case string(String)
        case floats([Float], shape: [Int])   // row-major (C order)
    }

    // MARK: reading

    public static func read(_ url: URL) throws -> [String: Value] {
        let data = try Data(contentsOf: url)
        var out: [String: Value] = [:]
        for (name, bytes) in try zipEntries(data, url) {
            let key = name.hasSuffix(".npy") ? String(name.dropLast(4)) : name
            out[key] = try parseNPY(bytes, "\(url.lastPathComponent):\(name)")
        }
        return out
    }

    static func u16(_ d: Data, _ i: Int) -> Int { Int(d[d.startIndex + i]) | Int(d[d.startIndex + i + 1]) << 8 }
    static func u32(_ d: Data, _ i: Int) -> Int { u16(d, i) | u16(d, i + 2) << 16 }
    static func u64(_ d: Data, _ i: Int) -> Int { u32(d, i) | u32(d, i + 4) << 32 }

    /// The entries, from the central directory (sizes there, or in its zip64 extra).
    static func zipEntries(_ d: Data, _ url: URL) throws -> [(String, Data)] {
        guard d.count >= 22 else { throw JamError("\(url.path): not a zip file") }
        var eocd = d.count - 22
        while eocd >= 0 && u32(d, eocd) != 0x06054b50 { eocd -= 1 }
        guard eocd >= 0 else { throw JamError("\(url.path): no zip directory") }
        var count = u16(d, eocd + 10), dirOffset = u32(d, eocd + 16)
        if dirOffset == 0xFFFFFFFF || count == 0xFFFF, eocd >= 20, u32(d, eocd - 20) == 0x07064b50 {
            let z64 = u64(d, eocd - 20 + 8)
            count = u64(d, z64 + 32)
            dirOffset = u64(d, z64 + 48)
        }
        var out: [(String, Data)] = []
        var p = dirOffset
        for _ in 0..<count {
            guard u32(d, p) == 0x02014b50 else { throw JamError("\(url.path): bad zip directory") }
            let method = u16(d, p + 10)
            var csize = u32(d, p + 20), usize = u32(d, p + 24)
            let nameLen = u16(d, p + 28), extraLen = u16(d, p + 30), commentLen = u16(d, p + 32)
            var local = u32(d, p + 42)
            let name = String(decoding: d[(d.startIndex + p + 46)..<(d.startIndex + p + 46 + nameLen)], as: UTF8.self)
            // zip64 extra: the 64-bit values, in order, for the fields that are 0xFFFFFFFF.
            var e = p + 46 + nameLen
            let extraEnd = e + extraLen
            while e + 4 <= extraEnd {
                let id = u16(d, e), len = u16(d, e + 2)
                if id == 1 {
                    var q = e + 4
                    if usize == 0xFFFFFFFF { usize = u64(d, q); q += 8 }
                    if csize == 0xFFFFFFFF { csize = u64(d, q); q += 8 }
                    if local == 0xFFFFFFFF { local = u64(d, q) }
                }
                e += 4 + len
            }
            let start = local + 30 + u16(d, local + 26) + u16(d, local + 28)
            let raw = d[(d.startIndex + start)..<(d.startIndex + start + csize)]
            switch method {
            case 0: out.append((name, Data(raw)))
            case 8: out.append((name, try inflate(Data(raw), size: usize)))
            default: throw JamError("\(url.path): unsupported zip compression \(method)")
            }
            p = extraEnd + commentLen
        }
        return out
    }

    /// Raw DEFLATE (what zip uses; Apple's COMPRESSION_ZLIB is raw deflate).
    static func inflate(_ src: Data, size: Int) throws -> Data {
        var dst = Data(count: max(size, 1))
        let n = dst.withUnsafeMutableBytes { dp in
            src.withUnsafeBytes { sp in
                compression_decode_buffer(dp.bindMemory(to: UInt8.self).baseAddress!, size,
                                          sp.bindMemory(to: UInt8.self).baseAddress!, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard n == size else { throw JamError("couldn't inflate a zip entry (\(n) of \(size) bytes)") }
        return dst.prefix(size)
    }

    static func parseNPY(_ d: Data, _ what: String) throws -> Value {
        guard d.count >= 10, d.prefix(6) == Data([0x93] + Array("NUMPY".utf8)) else { throw JamError("\(what): not a .npy array") }
        let major = d[d.startIndex + 6]
        let headerLen = major == 1 ? u16(d, 8) : u32(d, 8)
        let headerStart = major == 1 ? 10 : 12
        let header = String(decoding: d[(d.startIndex + headerStart)..<(d.startIndex + headerStart + headerLen)], as: UTF8.self)
        let body = d.dropFirst(headerStart + headerLen)
        guard let descr = header.firstMatch(of: /'descr':\s*'([^']*)'/)?.1,
              let shapeText = header.firstMatch(of: /'shape':\s*\(([^)]*)\)/)?.1 else { throw JamError("\(what): bad .npy header") }
        if header.contains("'fortran_order': True") { throw JamError("\(what): Fortran-order arrays aren't supported") }
        let shape = shapeText.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        let count = shape.reduce(1, *)
        switch descr {
        case let s where s.hasPrefix("<U"):   // UTF-32LE, NUL-padded
            let scalars = stride(from: 0, to: body.count - 3, by: 4).compactMap { i -> Unicode.Scalar? in
                let v = UInt32(u32(body, i))
                return v == 0 ? nil : Unicode.Scalar(v)
            }
            return .string(String(String.UnicodeScalarView(scalars)))
        case "<f2":
            guard body.count >= count * 2 else { throw JamError("\(what): short array") }
            let floats: [Float] = body.withUnsafeBytes { p in
                (0..<count).map { Float(Float16(bitPattern: p.loadUnaligned(fromByteOffset: $0 * 2, as: UInt16.self))) }
            }
            return .floats(floats, shape: shape)
        case "<f4":
            guard body.count >= count * 4 else { throw JamError("\(what): short array") }
            let floats: [Float] = body.withUnsafeBytes { p in (0..<count).map { p.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) } }
            return .floats(floats, shape: shape)
        default:
            throw JamError("\(what): unsupported array type \(descr)")
        }
    }

    // MARK: writing

    /// Writes the arrays (strings as <U, floats as float16 when `half`, else float32).
    public static func write(_ arrays: [(String, Value)], to url: URL, half: Bool = true) throws {
        var zip = Data(), directory = Data()
        func le16(_ v: Int) -> Data { withUnsafeBytes(of: UInt16(truncatingIfNeeded: v).littleEndian) { Data($0) } }
        func le32(_ v: Int) -> Data { withUnsafeBytes(of: UInt32(truncatingIfNeeded: v).littleEndian) { Data($0) } }
        for (key, value) in arrays {
            let body = npy(value, half: half)
            let name = Data("\(key).npy".utf8)
            let crc = crc32(body), offset = zip.count
            var common = le16(20) + le16(0) + le16(0)          // version needed, flags, method: stored
            common += le16(0) + le16(0x21)                      // time, date (1980-01-01)
            common += le32(crc) + le32(body.count) + le32(body.count) + le16(name.count) + le16(0)
            zip += le32(0x04034b50) + common + name + body
            directory += le32(0x02014b50) + le16(20) + common + le16(0) + le16(0) + le16(0) + le32(0) + le32(offset) + name
        }
        let dirOffset = zip.count
        zip += directory
        zip += le32(0x06054b50) + le16(0) + le16(0) + le16(arrays.count) + le16(arrays.count)
        zip += le32(directory.count) + le32(dirOffset) + le16(0)
        try zip.write(to: url, options: .atomic)
    }

    static func npy(_ value: Value, half: Bool) -> Data {
        let descr: String, shape: String, body: Data
        switch value {
        case .string(let s):
            let scalars = Array(s.unicodeScalars)
            descr = "<U\(max(1, scalars.count))"
            shape = "()"
            var b = Data()
            for u in scalars { withUnsafeBytes(of: u.value.littleEndian) { b.append(contentsOf: $0) } }
            if scalars.isEmpty { b.append(contentsOf: [0, 0, 0, 0]) }
            body = b
        case .floats(let f, let dims):
            shape = dims.count == 1 ? "(\(dims[0]),)" : "(" + dims.map(String.init).joined(separator: ", ") + ")"
            if half {
                descr = "<f2"
                body = f.map { Float16($0).bitPattern.littleEndian }.withUnsafeBufferPointer { Data(buffer: $0) }
            } else {
                descr = "<f4"
                body = f.withUnsafeBufferPointer { Data(buffer: $0) }
            }
        }
        var header = "{'descr': '\(descr)', 'fortran_order': False, 'shape': \(shape), }"
        while (10 + header.utf8.count + 1) % 64 != 0 { header += " " }
        header += "\n"
        var d = Data([0x93] + Array("NUMPY".utf8) + [1, 0])
        d += withUnsafeBytes(of: UInt16(header.utf8.count).littleEndian) { Data($0) }
        d += Data(header.utf8)
        return d + body
    }

    static let crcTable: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ d: Data) -> Int {
        var c: UInt32 = 0xFFFFFFFF
        for b in d { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return Int(c ^ 0xFFFFFFFF)
    }
}
