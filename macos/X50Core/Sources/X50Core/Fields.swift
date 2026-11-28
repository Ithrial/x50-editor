import Foundation

/// Field read/write over an unpacked dump buffer (port of src/core/fields.ts).
/// Writes touch only the field's own bits; reserved and neighbouring bits are preserved.

extension ParamField {
    /// Mask for the bits a single-byte field occupies (whole byte when no bit range).
    public var mask: Int {
        if let n = nbytes, n > 1 { return 0xff }
        guard let b = bits else { return 0xff }
        return ((1 << (b[1] - b[0] + 1)) - 1) << b[0]
    }
    /// Total value width in bits (multi-byte fields: MSB-part bits + 8 per following byte).
    public var bitWidth: Int {
        if let n = nbytes, n > 1 {
            let msb = bitsMsb.map { $0[1] - $0[0] + 1 } ?? 8
            return msb + 8 * (n - 1)
        }
        return bits.map { $0[1] - $0[0] + 1 } ?? 8
    }
    public var isSigned: Bool {
        switch ui {
        case .num(let n): return n.signed
        case .note(_, _, let s): return s
        case .piecewise(let p): return p.signed
        default: return false
        }
    }
}

public func toSigned(_ raw: Int, width: Int) -> Int { raw >= 1 << (width - 1) ? raw - (1 << width) : raw }
public func fromSigned(_ v: Int, width: Int) -> Int { v < 0 ? v + (1 << width) : v }

/// Raw unsigned value of a field inside an unpacked buffer.
public func getRaw(_ buf: [UInt8], _ f: ParamField) -> Int {
    if let n = f.nbytes, n > 1 {
        let lo = f.bitsMsb?[0] ?? 0
        let w = f.bitsMsb.map { $0[1] - $0[0] + 1 } ?? 8
        var v = (Int(buf[f.byte]) >> lo) & ((1 << w) - 1)
        for i in 1..<n { v = v * 256 + Int(buf[f.byte + i]) }
        return v
    }
    return (Int(buf[f.byte]) & f.mask) >> (f.bits?[0] ?? 0)
}

/// Write a raw unsigned value, touching only this field's bits.
public func setRaw(_ buf: inout [UInt8], _ f: ParamField, _ value: Int) {
    let w = f.bitWidth
    let v = value & ((1 << w) - 1)
    if let n = f.nbytes, n > 1 {
        for i in stride(from: n - 1, through: 1, by: -1) { buf[f.byte + i] = UInt8((value >> (8 * (n - 1 - i))) & 0xff) }
        let lo = f.bitsMsb?[0] ?? 0
        let msbW = f.bitsMsb.map { $0[1] - $0[0] + 1 } ?? 8
        let m = ((1 << msbW) - 1) << lo
        let part = (v >> (8 * (n - 1))) & ((1 << msbW) - 1)
        buf[f.byte] = UInt8((Int(buf[f.byte]) & ~m & 0xff) | ((part << lo) & m))
        return
    }
    let m = f.mask, sh = f.bits?[0] ?? 0
    buf[f.byte] = UInt8((Int(buf[f.byte]) & ~m & 0xff) | ((v << sh) & m))
}


extension ParamField {
    /// Marked "(only for microX)" in Korg's table: stored in the data, but the X50 does not act on it, and its
    /// PARAMETER CHANGE address belongs to something else on an X50 — never send it.
    public var isMicroXOnly: Bool { device?.lowercased().contains("microx") == true }
}
