import JamSessionCore
import SwiftUI

/// The session's album details, saved in the session and used when it's
/// published: the date, title, album folder, disc and notes.
struct AlbumInfoForm: View {
    @ObservedObject var controller: SessionController
    let session: Session

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
            GridRow {
                Text("Date:").gridColumnAlignment(.trailing).frame(width: 100, alignment: .trailing)
                SessionTextField(placeholder: "YYYY-MM-DD", value: session.date) { v in
                    guard let v, Self.isDate(v) else { controller.say("A date looks like 2026-12-16."); return }
                    controller.modify("Change Date") { $0.date = v }
                }
            }
            GridRow {
                Text("Title:").frame(width: 100, alignment: .trailing)
                SessionTextField(placeholder: session.destination ?? session.name, value: session.title) { v in
                    controller.modify("Change Album Title") { $0.title = v }
                }
            }
            GridRow {
                Text("Album folder:").frame(width: 100, alignment: .trailing)
                SessionTextField(placeholder: session.name, value: session.destination) { v in
                    controller.modify("Change Album Folder") { $0.destination = v }
                }
            }
            GridRow {
                Text("Disc:").frame(width: 100, alignment: .trailing)
                SessionTextField(placeholder: "none (for an album of several sessions: 1, 2…)",
                                 value: session.disc.map(String.init)) { v in
                    controller.modify("Change Disc") { $0.disc = v.flatMap { Int($0) }.flatMap { (1...99).contains($0) ? $0 : nil } }
                }
            }
            GridRow(alignment: .top) {
                Text("Notes:").frame(width: 100, alignment: .trailing)
                SessionTextField(placeholder: "shown with the album", value: session.notes, multiline: true) { v in
                    controller.modify("Change Album Notes") { $0.notes = v }
                }
            }
        }
    }

    static func isDate(_ s: String) -> Bool {
        s.wholeMatch(of: /\d{4}-\d{2}-\d{2}/) != nil
    }
}

/// Publishing's loudness matching: on/off and the target.
struct LoudnessSetting: View {
    @ObservedObject var controller: SessionController
    let master: MasterMix

    var body: some View {
        HStack(spacing: 6) {
            Toggle("Normalize loudness:", isOn: Binding(get: { master.normalizeLoudness },
                                                    set: { v in controller.modify(v ? "Normalize Loudness" : "Don't Normalize Loudness") { $0.master.normalizeLoudness = v } }))
            Stepper(value: Binding(get: { Double(master.loudnessLUFS) },
                                   set: { v in controller.modify("Change Loudness") { $0.master.loudnessLUFS = Float(v) } }),
                    in: -30...(-6), step: 1) {
                Text("\(Int(master.loudnessLUFS)) LUFS").monospacedDigit()
            }
            .disabled(!master.normalizeLoudness)
        }
        .help("When publishing, turn each song up or down to this loudness (a limiter keeps the peaks under −1 dBFS), "
              + "so the songs play at the same volume. −14 LUFS is what most streaming services play at.")
    }
}

/// File > Album Info…
struct AlbumInfoSheet: View {
    @ObservedObject var controller: SessionController
    @ObservedObject var document: SessionDocument
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Album Info for “\(document.session.name)”").font(.title2.weight(.semibold))
            Text("Saved with the session, and used when it's published.")
                .font(.callout).foregroundStyle(.secondary)
            AlbumInfoForm(controller: controller, session: document.session)
            HStack {
                Text("").frame(width: 100)
                LoudnessSetting(controller: controller, master: document.session.master)
            }
            HStack {
                Spacer()
                Button("Done") {
                    NSApp.keyWindow?.makeFirstResponder(nil)   // commit the field being edited
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 520)
    }
}
