import Foundation

/// Typed view of the generated `spec.json` (port of src/core/spec.ts). The JSON is derived from Korg's published
/// MIDI implementation by tools/parse_spec.py + tools/normalize_spec.py — never hand-edited.

public enum TableName: String, CaseIterable, Codable {
    case program, combination, multi, global, drumkit
    case arpPattern = "arp_pattern"
    case extControl = "ext_control"
}

public struct Option: Decodable, Equatable {
    public let value: Int
    public let label: String
    public init(value: Int, label: String) { self.value = value; self.label = label }
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        value = try c.decode(Int.self)
        label = try c.decode(String.self)
    }
}

public struct NumUi: Equatable {
    public var min: Int, max: Int, signed: Bool
    public var scale: Double?, offset: Double?
    public var unit: String?, hint: String?
    public var specials: [Option]
    public var ends: [String]?
}
public struct PiecewiseUi: Equatable {
    public var unit: String
    /// each segment: [firstRaw, lastRaw, valueAtFirst, step]
    public var segments: [[Double]]
    public var special: [Option]
    public var signed: Bool
}

public enum Ui: Decodable, Equatable {
    case enumerated([Option])
    case num(NumUi)
    case note(min: Int, max: Int, signed: Bool)
    case piecewise(PiecewiseUi)
    case effectType(max: Int)
    case bitflags(labels: [String])
    case raw(min: Int, max: Int, lookup: String?)

    private enum K: String, CodingKey {
        case type, options, min, max, signed, scale, offset, unit, hint, specials, ends, segments, special, labels, lookup
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "enum": self = .enumerated(try c.decode([Option].self, forKey: .options))
        case "num":
            self = .num(NumUi(min: try c.decode(Int.self, forKey: .min), max: try c.decode(Int.self, forKey: .max),
                              signed: try c.decode(Bool.self, forKey: .signed),
                              scale: try c.decodeIfPresent(Double.self, forKey: .scale), offset: try c.decodeIfPresent(Double.self, forKey: .offset),
                              unit: try c.decodeIfPresent(String.self, forKey: .unit), hint: try c.decodeIfPresent(String.self, forKey: .hint),
                              specials: try c.decodeIfPresent([Option].self, forKey: .specials) ?? [],
                              ends: try c.decodeIfPresent([String].self, forKey: .ends)))
        case "note": self = .note(min: try c.decode(Int.self, forKey: .min), max: try c.decode(Int.self, forKey: .max), signed: try c.decode(Bool.self, forKey: .signed))
        case "piecewise":
            self = .piecewise(PiecewiseUi(unit: try c.decode(String.self, forKey: .unit), segments: try c.decode([[Double]].self, forKey: .segments),
                                          special: try c.decodeIfPresent([Option].self, forKey: .special) ?? [],
                                          signed: try c.decodeIfPresent(Bool.self, forKey: .signed) ?? false))
        case "effectType": self = .effectType(max: try c.decode(Int.self, forKey: .max))
        case "bitflags": self = .bitflags(labels: try c.decode([String].self, forKey: .labels))
        case "raw": self = .raw(min: try c.decode(Int.self, forKey: .min), max: try c.decode(Int.self, forKey: .max), lookup: try c.decodeIfPresent(String.self, forKey: .lookup))
        default: throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "unknown ui type \(type)")
        }
    }
}

/// How a parameter is addressed in PARAMETER CHANGE messages: `[id, sub]` or an indexed form.
public enum ParaRef: Decodable, Equatable {
    case fixed([Int])
    case indexed(idx: String, sub: Int, index: Int)
    private struct Obj: Decodable { let idx: String; let sub: Int; let index: Int }
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let a = try? c.decode([Int].self) { self = .fixed(a) }
        else { let o = try c.decode(Obj.self); self = .indexed(idx: o.idx, sub: o.sub, index: o.index) }
    }
}

public struct ParamField: Decodable, Equatable {
    public let id: String
    public let byte: Int
    public let section: String
    public let name: String
    public let width: Int
    public let ui: Ui
    public let nbytes: Int?
    /// [lowBit, highBit] inside the byte
    public let bits: [Int]?
    public let bitsMsb: [Int]?
    public let para: ParaRef?
    public let device: String?
    /// repeat-block index (timbre/track/step number) for fields that occur many times
    public let repeatIndex: Int?
    private enum CodingKeys: String, CodingKey {
        case id, byte, section, name, width, ui, nbytes, bits, bitsMsb, para, device
        case repeatIndex = "repeat"
    }
}

public struct SpanField: Decodable, Equatable {
    public let byte: Int
    public let end: Int
    public let section: String
    public let kind: String
    public let name: String?
    public let paraId: Int?
    public let repeatIndex: Int?
    private enum CodingKeys: String, CodingKey {
        case byte, end, section, kind, name, paraId
        case repeatIndex = "repeat"
    }
}

public enum AnyField: Decodable, Equatable {
    case param(ParamField)
    case span(SpanField)
    private enum K: String, CodingKey { case ui }
    public init(from decoder: Decoder) throws {
        let probe = try decoder.container(keyedBy: K.self)
        self = probe.contains(.ui) ? .param(try ParamField(from: decoder)) : .span(try SpanField(from: decoder))
    }
}

public struct SpecTable: Decodable {
    public let id: Int
    public let size: Int
    public let fields: [AnyField]
    /// parameters only, in table order
    public var params: [ParamField] { fields.compactMap { if case .param(let p) = $0 { return p } else { return nil } } }
}

public struct UiErratum: Decodable, Equatable { public let table: String; public let name: String; public let reason: String }

public struct Spec: Decodable {
    public let schema: Int
    public let source: String
    public let tables: [String: SpecTable]
    public let uiErrata: [UiErratum]

    public func table(_ n: TableName) -> SpecTable { tables[n.rawValue]! }

    /// The bundled spec, decoded once.
    public static let shared: Spec = {
        let data = X50Resources.data("spec")
        do { return try JSONDecoder().decode(Spec.self, from: data) }
        catch { fatalError("spec.json does not decode: \(error)") }
    }()
    public static func load() throws -> Spec { shared }
}
