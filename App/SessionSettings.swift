import JamSessionCore
import SwiftUI

/// The session's album details, saved in the session and used when it's
/// published: the date, album title (also its folder's name), disc and notes.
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
                Text("Album title:").frame(width: 100, alignment: .trailing)
                SessionTextField(placeholder: session.name, value: session.title) { v in
                    controller.modify("Change Album Title") { $0.title = v }
                }
                .help("Also the album folder's name (without / \\ : * ? \" < > |)")
            }
            let folder = Publisher.folderName(session.albumTitle)
            if folder != session.albumTitle {
                GridRow {
                    Text("")
                    Text("Folder: \(folder)").font(.caption).foregroundStyle(.secondary)
                }
            }
            GridRow {
                Text("Disc:").frame(width: 100, alignment: .trailing)
                SessionTextField(placeholder: "none", value: session.disc.map(String.init), digitsOnly: true) { v in
                    controller.modify("Change Disc") { $0.disc = v.flatMap { Int($0) }.flatMap { (1...99).contains($0) ? $0 : nil } }
                }
            }
            GridRow(alignment: .top) {
                Text("Notes:").frame(width: 100, alignment: .trailing)
                SessionTextField(placeholder: "", value: session.notes, multiline: true) { v in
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

/// File > Session Settings… (and the master's button): the album details
/// and loudness, a summary of the session, and the band's default mix.
struct SessionSettingsSheet: View {
    @ObservedObject var controller: SessionController
    @ObservedObject var document: SessionDocument
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Session Settings for “\(document.session.name)”").font(.title2.weight(.semibold))
            HStack(alignment: .top, spacing: 16) {
                GroupBox("Album") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Saved with the session, and used when it's published.")
                            .font(.callout).foregroundStyle(.secondary)
                        AlbumInfoForm(controller: controller, session: document.session)
                        HStack {
                            Text("").frame(width: 100)
                            LoudnessSetting(controller: controller, master: document.session.master)
                        }
                    }
                    .padding(6)
                }
                .frame(width: 470)
                VStack(alignment: .leading, spacing: 14) {
                    roomsGroup
                    sessionSummary
                    bandGroup
                }
                .frame(width: 240)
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
    }

    /// The rooms the tracks' ambience and reverb sends go to.
    var roomsGroup: some View {
        let master = document.session.master
        return GroupBox("Rooms") {
            Grid(alignment: .leading, verticalSpacing: 6) {
                GridRow {
                    Text("Ambience").gridColumnAlignment(.trailing)
                    Picker("Ambience", selection: Binding(get: { master.ambienceRoom },
                                                          set: { v in controller.modify("Change Ambience Room") { $0.master.ambienceRoom = v } })) {
                        ForEach(reverbRooms, id: \.1) { Text($0.0).tag($0.1) }
                    }
                    .labelsHidden()
                    .help("The room the tracks' ambience sends go to")
                }
                GridRow {
                    Text("Reverb")
                    Picker("Reverb", selection: Binding(get: { master.reverbRoom },
                                                        set: { v in controller.modify("Change Reverb Room") { $0.master.reverbRoom = v } })) {
                        ForEach(reverbRooms, id: \.1) { Text($0.0).tag($0.1) }
                    }
                    .labelsHidden()
                    .help("The room the tracks' reverb sends go to")
                }
            }
            .padding(4)
        }
    }

    /// What the session is: the band, the songs, and how long.
    var sessionSummary: some View {
        let s = document.session
        let shared = s.songs.filter(\.share).count
        return GroupBox("Session") {
            VStack(alignment: .leading, spacing: 4) {
                if let band = controller.bandMixOwner { Text(band).fontWeight(.semibold) }
                Text("\(s.songs.count) songs, \(shared) shared")
                Text("\(s.tracks.count) tracks, \(clock(controller.duration)) recorded")
                let present = controller.sourcesPresent
                Button("Move R16 Recording to Trash…") { controller.trashSources() }
                    .disabled(present.isEmpty)
                    .controlSize(.small)
                    .padding(.top, 4)
                    .help(present.isEmpty ? "The R16 recording isn't there any more (or its drive isn't connected)."
                                          : "Moves " + present.map { $0.path(percentEncoded: false) }.joined(separator: ", ")
                                            + " to the Trash. The session keeps its own copy of the audio.")
            }
            .foregroundStyle(.secondary)
            .padding(4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.caption)
    }

    /// The band's default mix: what new sessions start with.
    var bandGroup: some View {
        let found = controller.bandMix
        return GroupBox("Band Default Mix") {
            VStack(alignment: .leading, spacing: 8) {
                if let owner = controller.bandMixOwner {
                    switch found?.1 {
                    case .saved?:
                        let date = found?.0.saved.map { $0.formatted(date: .abbreviated, time: .omitted) }
                        Text("\(owner)'s, saved \(date ?? "before")").foregroundStyle(.secondary)
                        Button("Use Band Default") { controller.useBandMix() }
                            .help("Give the tracks the band's default levels, pans, effects, instruments and order, "
                                  + "and its master (one undo step)")
                    case .reaper?:
                        Text("\(owner) has none saved yet; its REAPER template has levels, pans and sends")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Button("Use REAPER Template Mix") { controller.useBandMix() }
                            .help("Levels, pans, mutes and ambience/reverb sends from the band's template.RPP. "
                                  + "Its plugins (ReaComp, ReaEQ…) can't be read, so levels may need adjusting.")
                    case nil:
                        Text("\(owner) has none saved yet").foregroundStyle(.secondary)
                    }
                    Button("Save as Band Default…") { controller.saveBandMix() }
                        .help("New sessions of the band will start with this mix")
                } else {
                    Text("This session has no band").foregroundStyle(.secondary)
                }
            }
            .padding(4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.caption)
        .controlSize(.small)
    }
}
