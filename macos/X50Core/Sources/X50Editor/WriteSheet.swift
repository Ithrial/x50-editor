import SwiftUI
import X50Core

/// Store the open patch into one of the X50's memory slots (with confirmation and read-back verification).
struct WriteSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let kind = model.editor?.patch.kind ?? .program
        VStack(alignment: .leading, spacing: 14) {
            Text("Write to X50").font(.title2.weight(.semibold))
            if let ed = model.editor {
                Text("Store “\(ed.patch.name)” (\(kind.label.lowercased())) into the synth's memory.").foregroundStyle(.secondary)
            }
            if model.writeResult == nil {
                destination(kind)
                occupant(kind)
                Text("This replaces what is stored in that slot. Take a backup first (toolbar ▸ Back up X50) if you may want it back.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Label(model.writeResult!, systemImage: model.writeOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(model.writeOK ? Color.green : Color.orange)
            }
            HStack {
                if model.writeResult == nil {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Write", role: .destructive) { model.confirmWrite() }
                        .keyboardShortcut(.defaultAction).disabled(model.busy != nil || model.writeProtected)
                } else {
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20).frame(width: 460)
        .onChange(of: model.writeDest) { _ in model.refreshOccupant() }
    }

    @ViewBuilder private func destination(_ kind: PatchKind) -> some View {
        if kind == .global {
            Text("Global settings are a single block.").font(.callout)
        } else if kind == .program || kind == .combination {
            let banks = kind == .program ? 4 : 3
            HStack {
                Picker("Bank", selection: Binding(get: { model.writeDest / bankSize }, set: { model.writeDest = $0 * bankSize + model.writeDest % bankSize })) {
                    ForEach(0..<banks, id: \.self) { Text(String(Array("ABCDE")[$0])).tag($0) }
                }.frame(width: 120)
                Stepper("Number \(model.writeDest % bankSize)", value: Binding(get: { model.writeDest % bankSize }, set: { model.writeDest = model.writeDest / bankSize * bankSize + $0 }), in: 0...bankSize - 1)
            }
        } else {
            Stepper("Slot \(model.writeDest)", value: $model.writeDest, in: 0...kind.slotCount - 1)
        }
    }

    @ViewBuilder private func occupant(_ kind: PatchKind) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Destination: \(kind == .global ? "Global" : slotLabel(kind, model.writeDest))").font(.callout.weight(.medium))
            if model.writeProtected {
                Label("Memory protect is on for this kind of data. Turn it off on the X50 (Global mode), then reopen this sheet.", systemImage: "lock.fill").foregroundStyle(.orange).font(.callout)
            } else if let o = model.writeOccupant {
                Text("Currently stored there: “\(o)”").font(.callout).foregroundStyle(.orange)
            } else {
                Text("Reading the current contents…").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
