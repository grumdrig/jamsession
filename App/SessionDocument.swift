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

/// SwiftUI's documents autosave in place: closing an edited session saves it
/// without asking. Jam Session asks instead (Save, Don't Save, Cancel), as
/// when closing or quitting with unsaved changes in a classic Mac app, by
/// turning autosaving in place off for SwiftUI's document class.
@MainActor
enum AskBeforeClosing {
    private static var done = false

    static func install(for document: NSDocument) {
        guard !done else { return }
        done = true
        let cls: AnyClass = type(of: document)
        let sel = #selector(getter: NSDocument.autosavesInPlace)
        guard let meta = object_getClass(cls), let method = class_getClassMethod(cls, sel) else { return }
        let no: @convention(block) (AnyObject) -> Bool = { _ in false }
        let imp = imp_implementationWithBlock(no)
        if !class_addMethod(meta, sel, imp, method_getTypeEncoding(method)) {
            method_setImplementation(method, imp)
        }
        // Without autosaving in place, macOS would autosave copies elsewhere
        // (without the audio); there's no need.
        NSDocumentController.shared.autosavingDelay = 0
    }
}
