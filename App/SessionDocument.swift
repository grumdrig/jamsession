import JamSessionCore
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let jamSession = UTType(exportedAs: "com.grumdrig.jamsession.session")
}

/// A .jamsession package. Saving rewrites only session.json; the recording's
/// files are carried over from the package as it was read (macOS hard-links
/// unchanged files on save, so a save doesn't copy gigabytes of audio).
final class SessionDocument: ReferenceFileDocument, @unchecked Sendable {
    static var readableContentTypes: [UTType] { [.jamSession] }

    @Published var session: Session

    init() {
        let today = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        session = Session(name: today, date: today)
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.fileWrappers?[SessionPackage.sessionFile]?.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        session = try SessionPackage.decode(data, from: configuration.file.filename ?? SessionPackage.sessionFile)
    }

    func snapshot(contentType: UTType) throws -> Session { session }

    func fileWrapper(snapshot: Session, configuration: WriteConfiguration) throws -> FileWrapper {
        let json = FileWrapper(regularFileWithContents: try SessionPackage.encode(snapshot))
        json.preferredFilename = SessionPackage.sessionFile
        if let existing = configuration.existingFile, existing.isDirectory {
            if let old = existing.fileWrappers?[SessionPackage.sessionFile] { existing.removeFileWrapper(old) }
            existing.addFileWrapper(json)
            return existing
        }
        return FileWrapper(directoryWithFileWrappers: [SessionPackage.sessionFile: json])
    }
}
