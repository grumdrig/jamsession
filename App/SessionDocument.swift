import JamSessionCore
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let jamSession = UTType(exportedAs: "com.grumdrig.jamsession.session")
}

/// A .jamsession package. Saving writes only session.json, into the package
/// in place (see `DocumentSettings`); the recording never changes after
/// import. When the document system does write a whole package (Save As,
/// Duplicate, or a fallback), the recording's files are carried over from
/// the package as it was read.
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

/// Sessions save themselves: SwiftUI's documents autosave in place, so
/// edits are written as you go and closing or quitting never asks (undo goes
/// back). Two changes to SwiftUI's (private) document class:
///
/// - Versions history is off: each version of a package could keep a copy of
///   gigabytes of audio.
/// - Saving in place writes just session.json into the existing package
///   (atomically: a temporary file renamed over the old one), rather than
///   the document system writing a whole new package and swapping it in.
///   That copied the recording on every save on drives without hard links
///   (exFAT). Save As, Duplicate and anything unexpected go the usual way.
///   It's done inside NSDocument's own save (writeSafely), so the document
///   keeps track of the file and doesn't think another app changed it.
@MainActor
enum DocumentSettings {
    private static var done = false

    static func install(for document: NSDocument) {
        guard !done else { return }
        done = true
        let cls: AnyClass = type(of: document)
        turnOffVersions(cls)
        saveInPlace(cls)
    }

    private static func turnOffVersions(_ cls: AnyClass) {
        let sel = #selector(getter: NSDocument.preservesVersions)
        guard let meta = object_getClass(cls), let method = class_getClassMethod(cls, sel) else { return }
        let no: @convention(block) (AnyObject) -> Bool = { _ in false }
        let imp = imp_implementationWithBlock(no)
        if !class_addMethod(meta, sel, imp, method_getTypeEncoding(method)) {
            method_setImplementation(method, imp)
        }
    }

    private typealias WriteSafely = @convention(c) (AnyObject, Selector, NSURL, NSString, UInt,
                                                    AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool

    private static func saveInPlace(_ cls: AnyClass) {
        let sel = #selector(NSDocument.writeSafely(to:ofType:for:))
        guard let method = class_getInstanceMethod(cls, sel) else { return }
        let original = unsafeBitCast(method_getImplementation(method), to: WriteSafely.self)
        let block: @convention(block) (AnyObject, NSURL, NSString, UInt, AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool = {
            doc, url, type, op, error in
            if let log = UserDefaults.standard.string(forKey: "testSaveLog") {
                let line = "writeSafely op \(op) to \(url.path ?? "?") fileURL \((doc as? NSDocument)?.fileURL?.path ?? "nil")\n"
                if let h = FileHandle(forWritingAtPath: log) { h.seekToEndOfFile(); h.write(Data(line.utf8)); h.closeFile() }
                else { try? line.write(toFile: log, atomically: false, encoding: .utf8) }
            }
            if let doc = doc as? NSDocument, writeJSONInPlace(doc, url: url as URL, type: type as String, operation: op) {
                return true
            }
            return original(doc, sel, url, type, op, error)
        }
        let imp = imp_implementationWithBlock(block)
        if !class_addMethod(cls, sel, imp, method_getTypeEncoding(method)) {
            method_setImplementation(method, imp)
        }
    }

    /// Writes the document's session.json into the package already at `url`,
    /// if this is a save in place of an existing session; false otherwise
    /// (or if anything goes wrong), for the usual save to take over.
    nonisolated private static func writeJSONInPlace(_ doc: NSDocument, url: URL, type: String, operation: UInt) -> Bool {
        if UserDefaults.standard.bool(forKey: "testNoQuickSave") { return false }
        let inPlace: Set<UInt> = [NSDocument.SaveOperationType.saveOperation.rawValue,
                                  NSDocument.SaveOperationType.autosaveInPlaceOperation.rawValue]
        guard inPlace.contains(operation), let current = doc.fileURL,
              current.standardizedFileURL == url.standardizedFileURL else { return false }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        let recording = url.appending(path: "recording")
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue,
              fm.fileExists(atPath: recording.path) else { return false }
        do {
            // fileWrapper(ofType:), called as NSDocument's own save calls it (on
            // whatever thread the save runs on; Swift marks it main-actor only).
            let sel = NSSelectorFromString("fileWrapperOfType:error:")
            guard let m = class_getInstanceMethod(object_getClass(doc), sel) else { return false }
            typealias Make = @convention(c) (AnyObject, Selector, NSString, AutoreleasingUnsafeMutablePointer<NSError?>?) -> FileWrapper?
            var err: NSError?
            guard let wrapper = unsafeBitCast(method_getImplementation(m), to: Make.self)(doc, sel, type as NSString, &err),
                  let json = wrapper.fileWrappers?[SessionPackage.sessionFile]?.regularFileContents else { return false }
            try json.write(to: url.appending(path: SessionPackage.sessionFile), options: .atomic)
            savesInPlace.increment()
            return true
        } catch {
            return false
        }
    }

    /// How many saves went the quick way (for testing).
    nonisolated static let savesInPlace = Counter()

    final class Counter: @unchecked Sendable {
        private var n = 0
        private let lock = NSLock()
        func increment() { lock.withLock { n += 1 } }
        var value: Int { lock.withLock { n } }
    }
}
