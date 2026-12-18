import Foundation

/// Runs the Python helper (python/src/musicbiz/helper.py): JSON request in,
/// JSON response out. The app no longer uses it (everything it did is ported:
/// see Analyzer); `jamprobe compare` and `identify` still run it to check the
/// Swift port against musicbiz.
public struct Helper: Sendable {
    public var pythonDir: URL
    public var library: URL

    /// $JAMSESSION_PYTHON (default: the repo's python/ folder) and
    /// $JAMSESSION_LIBRARY (default: ~/Music/Jam Session).
    public static var standard: Helper {
        let env = ProcessInfo.processInfo.environment
        let python = env["JAMSESSION_PYTHON"].map { URL(filePath: $0) }
            ?? URL(filePath: #filePath).deletingLastPathComponent()   // Sources/JamSessionCore
                .deletingLastPathComponent().deletingLastPathComponent().appending(path: "python")
        return Helper(pythonDir: python, library: Library.standardURL)
    }

    public init(pythonDir: URL, library: URL) {
        self.pythonDir = pythonDir
        self.library = library
    }

    struct Failure: Decodable { var error: String }

    /// Runs `command`; progress lines from the helper go to `log`.
    public func run<R: Decodable & Sendable>(_ command: String, _ request: some Encodable, as: R.Type,
                                             log: @escaping @Sendable (String) -> Void = { _ in }) async throws -> R {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let input = try encoder.encode(request)
        let python = pythonDir.appending(path: ".venv/bin/python")
        guard FileManager.default.isExecutableFile(atPath: python.path) else {
            throw JamError("no Python helper at \(python.path) (see README: python/.venv)")
        }
        let process = Process()
        process.executableURL = python
        process.arguments = ["-m", "musicbiz.helper", command]
        process.currentDirectoryURL = pythonDir
        var env = ProcessInfo.processInfo.environment
        env["JAMSESSION_LIBRARY"] = library.path
        env["PYTHONUNBUFFERED"] = "1"
        process.environment = env
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        stderr.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            guard !data.isEmpty, let s = String(data: data, encoding: .utf8) else { return }
            for line in s.split(separator: "\n") { log(String(line)) }
        }

        let output: Data = try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global().async {
                do {
                    try process.run()
                    stdin.fileHandleForWriting.write(input)
                    try? stdin.fileHandleForWriting.close()
                    let data = stdout.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    stderr.fileHandleForReading.readabilityHandler = nil
                    cont.resume(returning: data)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        if let f = try? decoder.decode(Failure.self, from: output) { throw JamError(f.error) }
        do { return try decoder.decode(R.self, from: output) }
        catch {
            let text = String(data: output.prefix(500), encoding: .utf8) ?? ""
            throw JamError("helper \(command): unexpected response (\(error)): \(text)")
        }
    }
}

/// Jam Session's library: bands (with their song libraries) and setups.
public enum Library {
    public static var standardURL: URL {
        if let p = ProcessInfo.processInfo.environment["JAMSESSION_LIBRARY"] { return URL(filePath: p) }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: "Music/Jam Session")
    }

    /// A band's name from its band.yaml ("name: Jacks and Aces"), else its id.
    public static func bandName(_ id: String, library: URL = standardURL) -> String {
        let yaml = (try? String(contentsOf: library.appending(path: "bands/\(id)/band.yaml"), encoding: .utf8)) ?? ""
        for line in yaml.split(separator: "\n") where line.hasPrefix("name:") {
            let name = line.dropFirst(5).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\"'")))
            if !name.isEmpty { return name }
        }
        return id
    }
}

// MARK: - Helper requests and responses

public struct Band: Decodable, Sendable, Identifiable {
    public struct Channel: Decodable, Sendable { public var channel: Int; public var name: String; public var roles: [String] }
    public var id: String
    public var name: String
    public var publishDir: String?          // where its albums are published (snowmound.com's band folder)
    public var channels: [Channel]
}

public struct BandList: Decodable, Sendable {
    public var bands: [Band]
    public var setups: [String]
}

public struct AnalyzeRequest: Encodable, Sendable {
    public var recordings: [String]
    public var band: String?
    public var setup: String?
    public var guess = true
    public init(recordings: [String], band: String? = nil, setup: String? = nil) {
        self.recordings = recordings; self.band = band; self.setup = setup
    }
}

/// A recording's parts, tracks, and default name and date (helper `describe`).
public struct RecordingDescription: Decodable, Sendable {
    public struct Part: Decodable, Sendable { public var start: Double; public var dir: String }
    public struct Track: Decodable, Sendable {
        public var channel: Int
        public var name: String?
        public var pan: Float? = nil     // the setup's, e.g. stereo-mics' left and right
        public var partStart: Double
        public var file: String
        public var duration: Double
    }
    public var sessionName: String
    public var date: String
    public var recorded: String?
    public var r16Project: String?
    public var duration: Double
    public var parts: [Part]
    public var tracks: [Track]

    /// The label part of the default name (after the date).
    public var label: String {
        sessionName.count > 11 && sessionName.hasPrefix(date) ? String(sessionName.dropFirst(11)) : ""
    }
}

/// What the helper found in a recording: band, name, tracks and songs.
public struct Analysis: Decodable, Sendable {
    public typealias Part = RecordingDescription.Part
    public typealias Track = RecordingDescription.Track
    public struct Tried: Decodable, Sendable { public var band: String; public var name: String; public var confident: Int }
    public struct Song: Decodable, Sendable {
        public var start: Double
        public var end: Double
        public var name: String
        public var guess: String        // "confident", "maybe" or "none"
    }
    public var band: String?
    public var bandName: String?
    public var setup: String?
    public var bandsTried: [Tried]
    public var sessionName: String
    public var date: String
    public var recorded: String?
    public var r16Project: String?
    public var duration: Double
    public var parts: [Part]
    public var tracks: [Track]
    public var songs: [Song]

    public var description: RecordingDescription {
        RecordingDescription(sessionName: sessionName, date: date, recorded: recorded, r16Project: r16Project,
                             duration: duration, parts: parts, tracks: tracks)
    }
}

public struct LearnRequest: Encodable, Sendable {
    public struct Piece: Encodable, Sendable { public var path: String; public var position: Double; public var length: Double; public var offset: Double }
    public struct Song: Encodable, Sendable { public var name: String; public var start: Double; public var end: Double }
    public var band: String
    public var setup: String?
    public var group: String
    public var tracks: [[Piece]]
    public var songs: [Song]
}

public struct LearnResult: Decodable, Sendable {
    public var learned: [String]
    public var skipped: [String]
}

public struct IdentifyRequest: Encodable, Sendable {
    public var band: String
    public var setup: String?
    public var tracks: [[LearnRequest.Piece]]
    public var start: Double
    public var end: Double
    public var excludeGroup: String     // the session's own learned songs, which would match themselves
    public var count = 5
}

public struct IdentifyResult: Decodable, Sendable {
    public struct Match: Decodable, Sendable { public var name: String; public var cost: Double }
    public var matches: [Match]         // best first
    public var guess: String?           // what import would have named it, if sure enough
    public var level: String            // "confident", "maybe" or "none"
    public var margin: Double?
}
