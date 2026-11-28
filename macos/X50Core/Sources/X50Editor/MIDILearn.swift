import SwiftUI
import X50Core

/// A controller (channel + CC number) mapped to one parameter. Targets are strings so they survive restarts:
///   f|<kind>|<field uid>          a parameter from the patch tables
///   x|<kind>|<fx slot>|<sub id>   effect parameter number `sub` of whatever effect is loaded in that slot
struct CCBinding: Codable, Identifiable, Equatable {
    var device: String?       // input device it was learned from; nil = any device
    var channel: Int?         // 0-15; nil = any channel (omni)
    var cc: Int
    var target: String
    var label: String
    var invert = false
    var id: String { target }
    var match: CCMatch { CCMatch(device: device, channel: channel, cc: cc) }
    var source: String { (device ?? "any device") + " · " + (channel.map { "ch \($0 + 1)" } ?? "any channel") }
}

enum LearnKey {
    static func field(_ kind: PatchKind, _ f: ParamField) -> String { "f|\(kind.rawValue)|\(f.uid)" }
    static func fx(_ kind: PatchKind, _ slot: FxSlot, _ p: EffectParam) -> String { "x|\(kind.rawValue)|\(slot.rawValue)|\(p.sub)" }
}

/// Small dial button beside a parameter: click to learn, shows the mapped CC.
struct LearnBadge: View {
    @EnvironmentObject var model: AppModel
    let target: String
    let label: String

    var body: some View {
        let b = model.binding(for: target)
        let learning = model.learning?.target == target
        Button { learning ? model.cancelLearn() : model.startLearn(target: target, label: label) } label: {
            if learning { Text("move a control…").font(.caption2).foregroundStyle(.orange) }
            else if let b { Text("CC \(b.cc)").font(.caption2.monospacedDigit()).padding(.horizontal, 5).background(Capsule().fill(Color.accentColor.opacity(0.2))) }
            else { Image(systemName: "dial.low").foregroundStyle(.tertiary) }
        }
        .buttonStyle(.plain)
        .help(b == nil ? "MIDI learn: click, then move a knob or fader" : "Mapped to CC \(b!.cc) from \(b!.source) — right-click for options")
        .contextMenu {
            Button("MIDI Learn…") { model.startLearn(target: target, label: label) }
            if let b {
                Button(b.invert ? "Normal Direction" : "Invert Direction") { model.toggleInvert(target) }
                Button("Clear Mapping (CC \(b.cc))") { model.clearBinding(target) }
            }
        }
    }
}

struct MappingsSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("MIDI Mappings").font(.title2.weight(.semibold))
            Text("A mapped controller moves its parameter while that kind of patch is open, and is not forwarded to the X50. Click the dial beside any parameter to add one.")
                .font(.caption).foregroundStyle(.secondary)
            if model.bindings.isEmpty {
                Text("Nothing mapped yet.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 80)
            } else {
                List {
                    ForEach(model.bindings) { b in
                        HStack {
                            Text(b.label).lineLimit(1)
                            Spacer()
                            Text("CC \(b.cc) · \(b.device ?? "any device")").monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                            Picker("", selection: Binding(get: { b.channel ?? -1 }, set: { model.setBindingChannel(b.target, $0 < 0 ? nil : $0) })) {
                                Text("Any channel").tag(-1)
                                ForEach(0..<16, id: \.self) { Text("Ch \($0 + 1)").tag($0) }
                            }.labelsHidden().frame(width: 110)
                            Toggle("Invert", isOn: Binding(get: { b.invert }, set: { _ in model.toggleInvert(b.target) })).toggleStyle(.checkbox)
                            Button { model.clearBinding(b.target) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                        }
                    }
                }.frame(minHeight: 200)
            }
            HStack {
                Button("Clear All", role: .destructive) { model.clearAllBindings() }.disabled(model.bindings.isEmpty)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 720)
    }
}
