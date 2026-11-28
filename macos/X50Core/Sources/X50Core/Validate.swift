import Foundation

/// Does a raw field value lie inside what the spec descriptor allows (including special values)?
public func fieldValueOk(_ f: ParamField, _ raw: Int) -> Bool {
    switch f.ui {
    case .enumerated(let opts): return opts.contains { $0.value == raw }
    case .num(let u):
        let v = u.signed ? toSigned(raw, width: f.width) : raw
        return (v >= u.min && v <= u.max) || u.specials.contains { $0.value == raw }
    case .note(let lo, let hi, let signed):
        let v = signed ? toSigned(raw, width: f.width) : raw
        return v >= lo && v <= hi
    case .piecewise(let u):
        let v = u.signed ? toSigned(raw, width: f.width) : raw
        return (Double(v) >= u.segments[0][0] && Double(v) <= u.segments.last![1]) || u.special.contains { $0.value == raw }
    case .raw(let lo, let hi, _): return raw >= lo && raw <= hi
    case .bitflags(let labels): return raw < (1 << labels.count)
    case .effectType(let mx): return raw <= mx
    }
}

public struct Violation { public let field: ParamField; public let raw: Int }

/// Every parameter of `p` whose stored value the spec says is illegal. Empty for any patch the X50 itself produced.
public func validatePatch(_ p: Patch) -> [Violation] {
    var out: [Violation] = []
    for f in Spec.shared.table(p.kind.table).params {
        let raw = getRaw(p.data, f)
        if !fieldValueOk(f, raw) { out.append(Violation(field: f, raw: raw)) }
    }
    return out
}
