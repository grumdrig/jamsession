import Foundation

/// A published album folder on snowmound.com: its MP3s and album.json (a port
/// of musicbiz's album.py).
///
/// The site (list.js there) orders an album's songs by the disc-track number
/// at the start of each filename ("08 Red.mp3", "1-08 Red.mp3"), then by
/// filename, except for songs album.json places at a track number:
///     {"title": "...", "songs": [{"file": "01 Red.mp3", "track": 3}, ...]}
/// Song titles come from the MP3s' title tags, so filenames only need to be
/// unique and carry the number.
public enum Album {
    public static let file = "album.json"

    /// (disc, track) from a filename, as list.js reads it.
    public static func parseTrack(_ filename: String) -> (disc: Int?, track: Int?) {
        let stem = (filename as NSString).deletingPathExtension
        guard let m = stem.wholeMatch(of: /(?:(\d{1,2})-)?(\d+)\.? (.+)/) else { return (nil, nil) }
        return (m.1.flatMap { Int($0) }, Int(m.2))
    }

    /// The order list.js puts files in without album.json placements.
    static func siteOrder(_ names: [String]) -> [String] {
        names.sorted { a, b in
            let (da, ta) = parseTrack(a), (db, tb) = parseTrack(b)
            if (ta == nil) != (tb == nil) { return ta != nil }
            if (da ?? 1) != (db ?? 1) { return (da ?? 1) < (db ?? 1) }
            if (ta ?? 0) != (tb ?? 0) { return (ta ?? 0) < (tb ?? 0) }
            return a < b
        }
    }

    /// files: filename -> session ("band/name"). Sessions one after another
    /// (by disc, then session, whose name has its date), each in its own track order.
    static func wantedOrder(_ files: [String: String]) -> [String] {
        files.keys.sorted { a, b in
            let (da, ta) = parseTrack(a), (db, tb) = parseTrack(b)
            if (da ?? 1) != (db ?? 1) { return (da ?? 1) < (db ?? 1) }
            if files[a]! != files[b]! { return files[a]! < files[b]! }
            if (ta ?? 0) != (tb ?? 0) { return (ta ?? 0) < (tb ?? 0) }
            return a < b
        }
    }

    /// The date list.js reads from an album folder's name when album.json has
    /// none: YYYY-MM-DD, YY-MM-DD or YYYY at the start.
    static func folderDate(_ name: String) -> String? {
        let n = name.replacingOccurrences(of: "_", with: " ")
        if let m = n.prefixMatch(of: /(\d{4})-(\d{2})-(\d{2})/) { return "\(m.1)-\(m.2)-\(m.3)" }
        if let m = n.prefixMatch(of: /(\d{2})-(\d{2})-(\d{2})/) {
            let yy = Int(m.1)!
            return String(format: "%04d-%@-%@", yy + (yy < 50 ? 2000 : 1900), String(m.2), String(m.3))
        }
        if let m = n.prefixMatch(of: /(\d{4})/) { return "\(m.1)-01-01" }
        return nil
    }

    public static func read(_ folder: URL) throws -> [String: Any] {
        let url = folder.appending(path: file)
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        guard let config = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else {
            throw JamError("\(url.path): not a JSON object")
        }
        return config
    }

    /// album.json after a publish. files: the folder's MP3s from Jam Session
    /// or musicbiz (filename -> session); existing: every file in the folder.
    ///
    /// Sets the title (only if it differs from the folder's name, which the
    /// site shows otherwise) and notes if given, and the date to the session's date
    /// if that's newer than the album's. Entries for these files (or for files
    /// no longer there) are replaced by explicit track numbers when the
    /// filenames alone would put the sessions' songs out of order, e.g. two
    /// sessions both numbered from 01. Other entries and keys are kept.
    public static func update(_ config: [String: Any], files: [String: String], title: String?,
                              existing: Set<String>, date: String?, folder: String,
                              notes: String?) -> [String: Any] {
        var config = config
        if let title, !title.isEmpty {
            if title == folder { config.removeValue(forKey: "title") } else { config["title"] = title }
        }
        if let notes, !notes.isEmpty { config["notes"] = notes }
        if let date {
            let old = (config["date"] as? String) ?? folderDate(folder)
            if old == nil || old!.count == 10 && date > old! { config["date"] = date }
        }
        func oursOrGone(_ entry: Any) -> Bool {
            var f = (entry as? String) ?? ((entry as? [String: Any])?["file"] as? String) ?? ""
            f = (f as NSString).standardizingPath
            if f.contains("/") { return false }          // another album's song
            if (f as NSString).pathExtension.isEmpty { f += ".mp3" }
            return files[f] != nil || !existing.contains(f)
        }
        var songs = ((config["songs"] as? [Any]) ?? []).filter { !oursOrGone($0) }
        let order = wantedOrder(files)
        if order != siteOrder(Array(files.keys)) {
            songs += order.enumerated().map { ["file": $1, "track": $0 + 1] as [String: Any] }
        }
        if songs.isEmpty { config.removeValue(forKey: "songs") } else { config["songs"] = songs }
        return config
    }

    /// Writes album.json if it changed (and isn't empty with none there). True if written.
    @discardableResult
    public static func write(_ config: [String: Any], to folder: URL) throws -> Bool {
        let url = folder.appending(path: file)
        if FileManager.default.fileExists(atPath: url.path) {
            if let old = try? JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? NSDictionary,
               old.isEqual(to: config) { return false }
        } else if config.isEmpty {
            return false
        }
        var data = try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys,
                                                                               .withoutEscapingSlashes])
        data.append(0x0A)
        try data.write(to: url, options: .atomic)
        return true
    }
}
