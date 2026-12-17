import AVFoundation
import JamSessionCore
import SwiftUI

/// A strip of controls per track, and the master: the session's whole mix.
struct MixerPanel: View {
    @ObservedObject var controller: SessionController
    @ObservedObject var document: SessionDocument

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 10) {
                ForEach(document.session.tracks.indices, id: \.self) { i in
                    TrackStrip(controller: controller, id: document.session.tracks[i].id,
                               name: document.session.tracks[i].name,
                               mix: Binding(get: { document.session.tracks[i].mix },
                                            set: { m in controller.update { $0.tracks[i].mix = m } }))
                }
                Divider()
                masterStrip
            }
            .padding(10)
        }
    }

    var masterStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Master").font(.headline)
            Picker("Ambience", selection: Binding(get: { document.session.master.ambienceRoom },
                                                  set: { v in controller.modify("Change Ambience Room") { $0.master.ambienceRoom = v } })) {
                ForEach(reverbRooms, id: \.1) { Text($0.0).tag($0.1) }
            }
            Picker("Reverb", selection: Binding(get: { document.session.master.reverbRoom },
                                                set: { v in controller.modify("Change Reverb Room") { $0.master.reverbRoom = v } })) {
                ForEach(reverbRooms, id: \.1) { Text($0.0).tag($0.1) }
            }
            LabeledSlider(controller: controller, label: "Level", unit: "dB", range: -24...0,
                          value: Binding(get: { document.session.master.gainDB },
                                         set: { v in controller.update { $0.master.gainDB = v } }))
        }
        .frame(width: 210)
    }
}

let reverbRooms: [(String, Int)] = [
    ("Small room", AVAudioUnitReverbPreset.smallRoom), ("Medium room", .mediumRoom),
    ("Large room", .largeRoom), ("Medium hall", .mediumHall), ("Large hall", .largeHall),
    ("Plate", .plate), ("Medium chamber", .mediumChamber), ("Large chamber", .largeChamber),
    ("Cathedral", .cathedral),
].map { ($0.0, $0.1.rawValue) }

struct TrackStrip: View {
    @ObservedObject var controller: SessionController
    let id: String
    let name: String
    @Binding var mix: TrackMix

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(name).font(.headline).lineLimit(1)
                Spacer()
                Toggle("M", isOn: Binding(get: { mix.mute }, set: { v in
                    controller.beginContinuousEdit(); mix.mute = v; controller.endContinuousEdit(v ? "Mute" : "Unmute")
                }))
                .toggleStyle(.button).controlSize(.small).help("Mute")
                Toggle("S", isOn: Binding(get: { controller.soloed.contains(id) }, set: { _ in controller.toggleSolo(id) }))
                    .toggleStyle(.button).controlSize(.small).help("Solo (while listening; not saved)")
            }
            slider("Level", $mix.gainDB, -36...12, "dB")
            slider("Pan", $mix.pan, -1...1, "")
            slider("Low", $mix.lowDB, -12...12, "dB")
            slider("Mid", $mix.midDB, -12...12, "dB")
            slider("High", $mix.highDB, -12...12, "dB")
            slider("Compress", $mix.compression, 0...1, "")
            slider("Ambience", $mix.ambience, 0...1, "")
            slider("Reverb", $mix.reverb, 0...1, "")
        }
        .frame(width: 160)
        .padding(8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    func slider(_ label: String, _ value: Binding<Float>, _ range: ClosedRange<Float>, _ unit: String) -> some View {
        LabeledSlider(controller: controller, label: label, unit: unit, range: range, value: value,
                      actionName: "Change \(name) \(label)")
    }
}

/// A slider whose whole drag is one undo step. Double-click the value to reset it.
struct LabeledSlider: View {
    let controller: SessionController
    let label: String
    let unit: String
    let range: ClosedRange<Float>
    @Binding var value: Float
    var actionName: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(label).font(.caption)
                Spacer()
                Text(unit.isEmpty ? String(format: "%.2f", value) : String(format: "%+.1f %@", value, unit))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .onTapGesture(count: 2) {
                        controller.beginContinuousEdit()
                        value = range.contains(0) ? 0 : range.lowerBound
                        controller.endContinuousEdit("Reset \(label)")
                    }
            }
            Slider(value: $value, in: range) { editing in
                if editing { controller.beginContinuousEdit() }
                else { controller.endContinuousEdit(actionName ?? "Change \(label)") }
            }
            .controlSize(.small)
        }
    }
}
