import Foundation

/// Effect parameter tables from Korg's midifx.txt (port of src/core/effects.ts). Data: Resources/effects.json.

public struct EffectPart: Decodable, Equatable {
    public let ofs: Int
    /// [highBit, lowBit] as printed in midifx.txt
    public let bits: [Int]
}

public struct EffectParam: Decodable, Equatable {
    public let ofs: Int
    public let name: String
    public let sub: Int
    public let lo: Int
    public let hi: Int
    public let signed: Bool
    public let text: String
    public let width: Int
    public let bits: [Int]?
    public let parts: [EffectPart]?
    public let dmod: Bool?
    public let errata: Bool?

    /// bit-slices, most significant first
    public var slices: [EffectPart] { parts ?? [EffectPart(ofs: ofs, bits: bits ?? [7, 0])] }

    /// Smallest legal value. Korg prints a signed range as the two's-complement image of its minimum:
    /// 2-digit hex (e.g. D8 = -40) is an 8-bit image, 3-digit hex (e.g. 106 = -250) a 9-bit image.
    public var minValue: Int { !signed ? lo : (lo >= 256 ? lo - 512 : lo - 256) }
    public var maxValue: Int { hi }
}

public struct EffectDef: Decodable, Equatable {
    public let id: Int
    public let name: String
    public let params: [EffectParam]
    public let sharesWith: Int?
}

public struct EffectErratum: Decodable, Equatable { public let effect: Int; public let param: String; public let why: String }

struct EffectsFile: Decodable {
    let dmodSources: [String: String]
    let effects: [String: EffectDef]
    let errata: [EffectErratum]
}

public enum Effects {
    static let file: EffectsFile = {
        let data = X50Resources.data("effects")
        do { return try JSONDecoder().decode(EffectsFile.self, from: data) }
        catch { fatalError("effects.json does not decode: \(error)") }
    }()
    /// X50/microX: 1...89 (0 = No Effect)
    public static let count = 89
    public static var errata: [EffectErratum] { file.errata }
    public static var dmodSources: [String: String] { file.dmodSources }
    public static var all: [EffectDef] { file.effects.values.sorted { $0.id < $1.id } }

    public static func get(_ id: Int) -> EffectDef? { file.effects[String(id)] }
    public static func name(_ id: Int) -> String { id == 0 ? "No Effect" : (get(id)?.name ?? "Unknown (\(id))") }
    public static func options() -> [Option] { (0...count).map { Option(value: $0, label: name($0)) } }
}

/// The three effect slots present in program / combination / multi dumps (identical offsets in all three).
public enum FxSlot: String, CaseIterable, Hashable {
    case ifx, mfx1, mfx2
    public var label: String { switch self { case .ifx: "Insert FX"; case .mfx1: "Master FX 1"; case .mfx2: "Master FX 2" } }
    /// first byte of the 16-byte parameter block
    public var base: Int { switch self { case .ifx: 16; case .mfx1: 40; case .mfx2: 60 } }
    public var typeByte: Int { switch self { case .ifx: 32; case .mfx1: 56; case .mfx2: 76 } }
}

public struct RangeError: Error, CustomStringConvertible, LocalizedError {
    public let message: String
    public init(_ m: String) { message = m }
    public var description: String { message }
    public var errorDescription: String? { message }
}

/// Read a parameter from the effect block that starts at `base` in an unpacked dump.
public func readEffectParam(_ buf: [UInt8], base: Int, _ p: EffectParam) -> Int {
    var v = 0
    for pt in p.slices {
        let hi = pt.bits[0], lo = pt.bits[1], w = hi - lo + 1
        v = v * (1 << w) + ((Int(buf[base + pt.ofs]) >> lo) & ((1 << w) - 1))
    }
    return p.signed && v >= 1 << (p.width - 1) ? v - (1 << p.width) : v
}

/// Write a parameter, touching only its own bits.
public func writeEffectParam(_ buf: inout [UInt8], base: Int, _ p: EffectParam, _ value: Int) throws {
    if value < p.minValue || value > p.maxValue { throw RangeError("\(p.name): \(value) outside \(p.minValue)...\(p.maxValue)") }
    var u = value < 0 ? value + (1 << p.width) : value
    for pt in p.slices.reversed() {
        let hi = pt.bits[0], lo = pt.bits[1], w = hi - lo + 1
        let mask = ((1 << w) - 1) << lo
        let idx = base + pt.ofs
        buf[idx] = UInt8((Int(buf[idx]) & ~mask & 0xff) | (((u % (1 << w)) << lo) & mask))
        u >>= w
    }
}

/// Current effect id and definition for a slot in an unpacked dump.
public func slotEffect(_ buf: [UInt8], _ slot: FxSlot) -> (id: Int, def: EffectDef?) {
    let id = Int(buf[slot.typeByte])
    return (id, Effects.get(id))
}
