import SwiftUI
import X50Core

/// Bottom drawer: choose the controller, forward its notes to the X50, and manage MIDI-learn mappings.
struct MIDIPanel: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 6) {
            if let l = model.learning {
                HStack {
                    Image(systemName: "dial.medium").foregroundStyle(.orange)
                    Text("Move a knob or fader on your controller to map it to **\(l.label)**").font(.callout)
                    Spacer()
                    Button("Cancel") { model.cancelLearn() }
                }
            }
            HStack(spacing: 14) {
                Menu {
                    if model.midiInputs.isEmpty { Text("No MIDI inputs found") }
                    ForEach(model.midiInputs, id: \.self) { name in
                        Toggle(name, isOn: Binding(get: { model.enabledInputs.contains(name) },
                                                   set: { on in if on { model.enabledInputs.insert(name) } else { model.enabledInputs.remove(name) } }))
                    }
                } label: { Label("MIDI inputs: \(model.inputSummary)", systemImage: "pianokeys") }
                    .frame(maxWidth: 330).help("Tick every controller you want to use at the same time")
                Picker("Forward notes on", selection: $model.midiChannel) {
                    Text("As played").tag(0)
                    ForEach(1...16, id: \.self) { Text("\($0)").tag($0) }
                }.frame(maxWidth: 170)
                Activity()
                Spacer()
                Button { model.showMappings = true } label: { Label("Mappings (\(model.bindings.count))", systemImage: "dial.low") }
                    .help("Review or remove MIDI-learn mappings")
                Button(role: .destructive) { model.panic() } label: { Label("Panic", systemImage: "stop.circle") }
                    .help("Release every note and reset sustain on all 16 channels")
            }.disabled(!model.isConnected)
        }
        .padding(.horizontal, 12).padding(.vertical, 8).background(.bar)
    }
}

/// Lights up while the controller is sending something.
struct Activity: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            let on = model.player?.recentActivity ?? false
            HStack(spacing: 5) {
                Circle().fill(on ? Color.green : Color.secondary.opacity(0.35)).frame(width: 9, height: 9)
                Text(model.enabledInputs.isEmpty ? "no controller" : on ? "receiving" : "waiting").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
