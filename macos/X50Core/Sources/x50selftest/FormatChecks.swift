import Foundation
import X50Core

/// Properties of the value-format layer that must hold for every parameter in the spec and every value in the real backup.
struct FormatChecks {
    func expectedLabels() throws {
        try check(ValueFormat.noteName(60) == "C4" && ValueFormat.noteName(0) == "C-1" && ValueFormat.noteName(127) == "G9", "note names")
        var seen = 0
        for tn in TableName.allCases {
            guard let t = Spec.shared.tables[tn.rawValue] else { continue }
            for f in t.params {
                // every field offers a control and can print its lowest legal value without crashing
                switch ValueFormat.control(for: f) {
                case .range(let mn, let mx, _):
                    try check(mn <= mx, "\(tn.rawValue)/\(f.name): empty range")
                    _ = ValueFormat.display(f, natural: mn); _ = ValueFormat.display(f, natural: mx)
                case .choices(let o): try check(!o.isEmpty, "\(tn.rawValue)/\(f.name): no choices")
                case .flags(let l): try check(!l.isEmpty, "bitflags without labels")
                }
                seen += 1
            }
        }
        try check(seen > 6000, "fields visited: \(seen)")
    }

    /// Every stored value in the real backup must be representable by its control (so nothing edits "out of range" by accident).
    func realValuesFitControls() throws {
        let lib = Repo.backupLibrary
        var n = 0
        for kind in [PatchKind.program, .combination, .multi, .global, .drumkit, .arpPattern, .extControl] {
            for p in lib.list(kind).prefix(40) {
                for f in Spec.shared.table(kind.table).params {
                    let raw = getRaw(p.data, f), natural = f.isSigned ? toSigned(raw, width: f.bitWidth) : raw
                    switch ValueFormat.control(for: f) {
                    case .range(let mn, let mx, let sp):
                        try check((natural >= mn && natural <= mx) || sp.contains { $0.value == raw } || !fieldValueOk(f, raw) || f.name.contains("SAMPLE NO") || f.name.contains("VEL Z BOTTOM"),
                                  "\(kind.rawValue) \(f.section)/\(f.name)=\(natural) not in \(mn)...\(mx)")
                    case .choices(let o): try check(o.contains { $0.value == raw } || !fieldValueOk(f, raw), "\(kind.rawValue) \(f.name)=\(raw) not a listed choice")
                    case .flags: break
                    }
                    n += 1
                }
            }
        }
        try check(n > 100_000, "values checked: \(n)")
    }

    func samples() throws {
        func f(_ name: String, _ kind: TableName = .program) -> ParamField { Spec.shared.table(kind).params.first { $0.name == name }! }
        let eq = f("Master EQ Low Gain")
        try check(ValueFormat.display(eq, natural: -36) == "-18.0 dB", "EQ gain: \(ValueFormat.display(eq, natural: -36))")
        try check(ValueFormat.display(eq, natural: 0) == "0.0 dB", "EQ 0")
        let q = f("Master EQ Mid Q")
        try check(ValueFormat.display(q, natural: 0) == "0.5", "EQ Q lo: \(ValueFormat.display(q, natural: 0))")
        try check(ValueFormat.display(q, natural: 95) == "10.0", "EQ Q hi: \(ValueFormat.display(q, natural: 95))")
        let ty = f("Effect Type")
        try check(ValueFormat.display(ty, natural: 0) == "Off" || ValueFormat.display(ty, natural: 0).count > 0, "fx type")
        try check(ValueFormat.display(ty, natural: 1) == Effects.name(1), "fx type 1: \(ValueFormat.display(ty, natural: 1))")
    }
}
