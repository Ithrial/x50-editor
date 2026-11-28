import SwiftUI
import X50Core

/// One parameter row, driven entirely by the field's spec descriptor.
struct FieldRow: View {
    @EnvironmentObject var model: AppModel
    let f: ParamField

    var body: some View {
        let natural = model.value(f)
        LabeledContent {
            control(natural)
        } label: {
            HStack(spacing: 6) {
                Text(f.name).help("\(f.section) — byte \(f.byte)")
                if let k = model.editor?.patch.kind { LearnBadge(target: LearnKey.field(k, f), label: "\(k.label) · \(f.name)") }
            }
        }
    }

    @ViewBuilder private func control(_ natural: Int) -> some View {
        switch ValueFormat.control(for: f) {
        case .choices(let opts):
            let raw = ValueFormat.raw(f, natural: natural)
            Picker("", selection: Binding(get: { raw }, set: { model.set(f, f.isSigned ? toSigned($0, width: f.bitWidth) : $0) })) {
                if !opts.contains(where: { $0.value == raw }) { Text("\(raw) (unlisted)").tag(raw) }
                ForEach(opts, id: \.value) { Text($0.label).tag($0.value) }
            }.labelsHidden().frame(maxWidth: 260, alignment: .trailing)
        case .range(let mn, let mx, let specials):
            RangeControl(f: f, natural: natural, mn: mn, mx: mx, specials: specials)
        case .flags(let labels):
            let raw = ValueFormat.raw(f, natural: natural)
            HStack {
                ForEach(0..<labels.count, id: \.self) { i in
                    Toggle(labels[i], isOn: Binding(get: { raw >> i & 1 == 1 }, set: { on in model.set(f, on ? raw | 1 << i : raw & ~(1 << i)) }))
                        .toggleStyle(.button)
                }
            }
        }
    }
}

struct RangeControl: View {
    @EnvironmentObject var model: AppModel
    let f: ParamField
    let natural: Int
    let mn: Int, mx: Int
    let specials: [Option]

    var body: some View {
        let raw = ValueFormat.raw(f, natural: natural)
        let isSpecial = specials.contains { $0.value == raw }
        HStack(spacing: 8) {
            if mx - mn >= 1 {
                Slider(value: Binding(get: { Double(min(max(natural, mn), mx)) }, set: { model.set(f, Int($0.rounded())) }),
                       in: Double(mn)...Double(mx))
                    .frame(minWidth: 120, maxWidth: 260)
                    .opacity(isSpecial ? 0.4 : 1)
            }
            Text(ValueFormat.display(f, natural: natural))
                .monospacedDigit().frame(width: 96, alignment: .trailing)
            Stepper("", value: Binding(get: { natural }, set: { model.set(f, min(max($0, mn), mx)) }), in: mn...mx).labelsHidden()
            if !specials.isEmpty {
                Menu {
                    ForEach(specials, id: \.value) { s in Button(s.label) { model.set(f, f.isSigned ? toSigned(s.value, width: f.bitWidth) : s.value) } }
                } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).frame(width: 28)
            }
        }
    }
}

/// An effect's parameters, laid out from midifx.txt.
struct EffectPage: View {
    @EnvironmentObject var model: AppModel
    let slot: FxSlot

    var body: some View {
        let typeID = Int(model.editor?.data[slot.typeByte] ?? 0)
        Form {
            Section(slot.label) {
                Picker("Effect type", selection: Binding(get: { typeID }, set: { model.setEffectType(slot, $0) })) {
                    ForEach(Effects.options(), id: \.value) { Text($0.value == 0 ? "No effect" : "\($0.value). \($0.label)").tag($0.value) }
                }
            }
            if let def = Effects.get(typeID) {
                Section("Parameters") {
                    ForEach(def.params.filter { !$0.name.lowercased().contains("reserved") }, id: \.sub) { p in
                        EffectParamRow(slot: slot, p: p)
                    }
                }
            } else if typeID != 0 {
                Text("Effect type \(typeID) is not defined for the X50.").foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }
}

struct EffectParamRow: View {
    @EnvironmentObject var model: AppModel
    let slot: FxSlot
    let p: EffectParam

    var body: some View {
        let v = model.editor.map { readEffectParam($0.data, base: slot.base, p) } ?? 0
        LabeledContent {
            switch ValueFormat.control(for: p) {
            case .choices(let o):
                Picker("", selection: Binding(get: { v }, set: { model.setEffectParam(slot, p, $0) })) {
                    ForEach(o, id: \.value) { Text($0.label).tag($0.value) }
                }.labelsHidden().frame(maxWidth: 220)
            case .range(let mn, let mx, _):
                HStack(spacing: 8) {
                    if mx > mn {
                        Slider(value: Binding(get: { Double(min(max(v, mn), mx)) }, set: { model.setEffectParam(slot, p, Int($0.rounded())) }),
                               in: Double(mn)...Double(mx)).frame(minWidth: 120, maxWidth: 260)
                    }
                    Text(ValueFormat.display(p, value: v)).monospacedDigit().frame(width: 60, alignment: .trailing)
                    Stepper("", value: Binding(get: { v }, set: { model.setEffectParam(slot, p, min(max($0, mn), mx)) }), in: mn...mx).labelsHidden()
                }
            case .flags: EmptyView()
            }
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(p.name)
                    if let k = model.editor?.patch.kind { LearnBadge(target: LearnKey.fx(k, slot, p), label: "\(slot.label) · \(p.name)") }
                }
                if !p.text.isEmpty { Text(p.text).font(.caption2).foregroundStyle(.secondary) }
            }
        }
    }
}

extension ParamField {
    /// `id` repeats across timbres/keys/steps; this does not.
    var uid: String { "\(id)#\(repeatIndex ?? 0)@\(byte)" }
}
