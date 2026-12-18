import AppKit
import JamSessionCore
import SwiftUI

/// What the app shows when no session is open: Import, Open, and recent sessions.
/// At launch, the session you quit with open is reopened instead.
struct WelcomeView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var recents: [URL] = []
    @State private var selection: URL?

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 14) {
                Spacer()
                Image(systemName: "music.mic").font(.system(size: 54)).foregroundStyle(.tint)
                Text("Jam Session").font(.largeTitle.weight(.semibold))
                Spacer().frame(height: 10)
                Button { importRecording() } label: {
                    Label("Import Recording…", systemImage: "square.and.arrow.down").frame(width: 190)
                }
                .controlSize(.large)
                Button { NSDocumentController.shared.openDocument(nil) } label: {
                    Label("Open Session…", systemImage: "folder").frame(width: 190)
                }
                .controlSize(.large)
                Spacer()
            }
            .frame(width: 300)
            .padding()

            Divider()

            VStack(alignment: .leading, spacing: 0) {
                Text("Recent Sessions").frame(maxWidth: .infinity, alignment: .leading).font(.headline).padding([.top, .horizontal], 14).padding(.bottom, 6)
                if recents.isEmpty {
                    Text("None yet.").foregroundStyle(.secondary).padding(14)
                    Spacer()
                } else {
                    List(recents, id: \.self, selection: $selection) { url in
                        RecentRow(url: url)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { open(url) }
                            .onTapGesture { selection = url }
                    }
                    .onKeyPress(.return) { selection.map(open); return .handled }
                }
            }
            .frame(width: 340)
        }
        .frame(height: 380)
        .onAppear {
            recents = AppState.shared.recentSessions
            AppState.shared.welcomeShown = true
        }
        .onDisappear { AppState.shared.welcomeShown = false }
        .task { await reopenAtLaunch() }
    }

    private func importRecording() {
        ImportModel.shared.chooseAndBegin {
            openWindow(id: "import")
            dismissWindow(id: "welcome")
        }
    }

    private func open(_ url: URL) {
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
            if let error { NSApp.presentError(error) }
        }
    }

    /// At launch: reopen the session that was open when the app quit (unless
    /// macOS already restored it), and close this window if a session is open.
    private func reopenAtLaunch() async {
        guard AppState.shared.launching else { return }
        AppState.shared.launching = false
        if AppState.shared.testing {   // a test copy: leave the user's sessions alone
            if !NSDocumentController.shared.documents.isEmpty || UserDefaults.standard.string(forKey: "testImport") != nil {
                dismissWindow(id: "welcome")
            }
            return
        }
        try? await Task.sleep(for: .milliseconds(400))   // let macOS restore windows first
        if !NSDocumentController.shared.documents.isEmpty { dismissWindow(id: "welcome"); return }
        if let last = AppState.shared.lastSession, FileManager.default.fileExists(atPath: last.path) {
            open(last)
        }
    }
}

struct RecentRow: View {
    let url: URL

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(url.deletingPathExtension().lastPathComponent).font(.body.weight(.medium))
            Text(url.deletingLastPathComponent().path(percentEncoded: false)
                    .replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
        .padding(.vertical, 2)
    }
}

/// App-wide bookkeeping for which session to reopen at launch.
@MainActor
final class AppState {
    static let shared = AppState()
    var launching = true
    var welcomeShown = false
    var terminating = false
    /// Launched for testing (-testSnapshot, -testImport): don't reopen or
    /// record sessions, so a test copy never touches the user's.
    let testing = ["testSnapshot", "testImport"].contains { UserDefaults.standard.string(forKey: $0) != nil }

    /// The session that was open when the app last quit (nil if it was closed first).
    var lastSession: URL? {
        get { UserDefaults.standard.string(forKey: "lastSession").map { URL(filePath: $0) } }
        set { UserDefaults.standard.set(newValue?.path, forKey: "lastSession") }
    }

    func didOpen(_ url: URL?) {
        guard let url, !testing else { return }
        lastSession = url
        var list = UserDefaults.standard.stringArray(forKey: "recentSessions") ?? []
        list.removeAll { $0 == url.path }
        list.insert(url.path, at: 0)
        UserDefaults.standard.set(Array(list.prefix(12)), forKey: "recentSessions")
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
    }

    /// Sessions opened lately, newest first (ours, then any others macOS remembers).
    var recentSessions: [URL] {
        var urls = (UserDefaults.standard.stringArray(forKey: "recentSessions") ?? []).map { URL(filePath: $0) }
        for u in NSDocumentController.shared.recentDocumentURLs where !urls.contains(where: { $0.path == u.path }) {
            urls.append(u)
        }
        return urls.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func didClose(_ url: URL?) {
        guard !terminating, !testing else { return }   // quitting: reopen it next time
        let open = NSDocumentController.shared.documents.compactMap(\.fileURL).filter { $0 != url }
        lastSession = open.last
    }
}

/// Turns off the Open dialog that document apps show at launch (the welcome
/// window does its job), and notes when the app is quitting.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.set(false, forKey: "NSShowAppCentricOpenPanelInsteadOfUntitledFile")
        // Don't warn, when closing a session on a drive without version storage
        // (exFAT), that its old versions won't be kept: we don't keep them anywhere.
        UserDefaults.standard.set(true, forKey: "NSDocumentSuppressTempVersionStoreWarning")
        // Sessions save themselves, without Versions (see DocumentSettings),
        // set as soon as there's a session document to find SwiftUI's class from.
        NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: .main) { n in
            let window = n.object as? NSWindow
            MainActor.assumeIsolated {
                if let window, let doc = NSDocumentController.shared.document(for: window) {
                    DocumentSettings.install(for: doc)
                }
            }
        }
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated { AppState.shared.terminating = true }
        return .terminateNow
    }
}
