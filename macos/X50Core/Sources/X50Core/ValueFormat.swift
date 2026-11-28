import Foundation

/// How a parameter should be presented, derived from its spec descriptor. UI-agnostic.
public enum Control: Equatable {
    /// pick one of a fixed list (raw value → label)
    case choices([Option])
    /// a number in `min...max` (natural units); `specials` are extra raw values outside the range ("Step", "KeyOff"…)
    case range(min: Int, max: Int, specials: [Option])
    /// independent on/off bits
    case flags([String])
}

public enum ValueFormat {
    public static let noteNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

    /// "C4" = MIDI note 60
    public static func noteName(_ n: Int) -> String { "\(noteNames[((n % 12) + 12) % 12])\(Int((Double(n) / 12).rounded(.down)) - 1)" }

    public static func control(for f: ParamField) -> Control {
        switch f.ui {
        case .enumerated(let o): return .choices(o)
        case .num(let n): return .range(min: n.min, max: n.max, specials: n.specials)
        case .note(let mn, let mx, _): return .range(min: mn, max: mx, specials: [])
        case .piecewise(let p):
            let lo = Int(p.segments.first?[0] ?? 0), hi = Int(p.segments.last?[1] ?? 0)
            return .range(min: lo, max: hi, specials: p.special)
        case .effectType(let mx): return .choices((0...mx).map { Option(value: $0, label: $0 == 0 ? "Off" : (Effects.get($0)?.name ?? "Effect \($0)")) })
        case .bitflags(let labels): return .flags(labels)
        case .raw(let mn, let mx, _): return .range(min: mn, max: mx, specials: [])
        }
    }

    /// The value as the stored raw bits (what specials / enum options are keyed by).
    public static func raw(_ f: ParamField, natural: Int) -> Int { f.isSigned ? fromSigned(natural, width: f.bitWidth) : natural }

    private static func trim(_ v: Double, step: Double) -> String {
        let a = abs(step)
        let decimals = (a >= 1 || a == 0 || !a.isFinite) ? 0 : max(0, min(3, Int((-log10(a)).rounded(.up))))
        return String(format: "%.\(decimals)f", v)
    }

    /// Human-readable value (natural units; the stored raw value is derived).
    public static func display(_ f: ParamField, natural: Int) -> String {
        let raw = raw(f, natural: natural)
        switch f.ui {
        case .enumerated(let o): return o.first { $0.value == raw }?.label ?? "\(raw)"
        case .effectType(let mx):
            if raw == 0 { return "Off" }
            return raw <= mx ? (Effects.get(raw)?.name ?? "Effect \(raw)") : "\(raw)"
        case .num(let n):
            if let s = n.specials.first(where: { $0.value == raw }) { return s.label }
            if let sc = n.scale, let off = n.offset {
                return trim(Double(natural) * sc + off, step: sc) + (n.unit.map { " " + $0 } ?? "")
            }
            return "\(natural)"
        case .note: return noteName(natural)
        case .piecewise(let p):
            if let s = p.special.first(where: { $0.value == raw }) { return s.label }
            guard let seg = p.segments.first(where: { natural >= Int($0[0]) && natural <= Int($0[1]) }) else { return "\(natural)" }
            let v = seg[2] + Double(natural - Int(seg[0])) * seg[3]
            return trim(v, step: seg[3]) + (p.unit.isEmpty ? "" : " " + p.unit)
        case .bitflags(let l): return (0..<l.count).filter { raw >> $0 & 1 == 1 }.map { l[$0] }.joined(separator: ", ")
        case .raw: return "\(natural)"
        }
    }

    /// How an effect parameter should be presented (the value is the natural, possibly negative, number).
    public static func control(for p: EffectParam) -> Control {
        if p.dmod == true, p.name.hasSuffix(": Src") {
            let opts = Effects.dmodSources.compactMap { k, v in Int(k).map { Option(value: $0, label: v) } }.sorted { $0.value < $1.value }
            return .choices(opts.filter { $0.value >= p.minValue && $0.value <= p.maxValue })
        }
        return .range(min: p.minValue, max: p.maxValue, specials: [])
    }

    /// Display for one effect parameter value; the published range text ("0.05~50.00Hz") is shown as a hint by the UI.
    public static func display(_ p: EffectParam, value: Int) -> String {
        if p.dmod == true, p.name.hasSuffix(": Src") { return Effects.dmodSources[String(value)] ?? "\(value)" }
        return "\(value)"
    }
}
