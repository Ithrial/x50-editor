import Foundation

/// Korg X50 SysEx transport codec (port of src/core/sysex.ts).
/// Source: Korg "X50/microX MIDI Implementation" v1.0 — Function list, *5 (7→8 packing), *19 (value format).
/// Pure functions over `[UInt8]`; no I/O and no CoreMIDI, so it is fully testable.

public struct SysexError: Error, CustomStringConvertible, LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
    public var errorDescription: String? { message }
}

public let korgID: UInt8 = 0x42
public let x50Family: UInt8 = 0x7a

/// Function codes (5th byte of the exclusive message).
public enum Fn {
    // requests (host -> synth)
    public static let modeStateRequest: UInt8 = 0x12
    public static let currentProgramDumpRequest: UInt8 = 0x10
    public static let programDumpRequest: UInt8 = 0x1c
    public static let currentCombinationDumpRequest: UInt8 = 0x19
    public static let combinationDumpRequest: UInt8 = 0x1d
    public static let currentMultiDumpRequest: UInt8 = 0x16
    public static let multiDumpRequest: UInt8 = 0x18
    public static let globalDumpRequest: UInt8 = 0x0e
    public static let drumkitDumpRequest: UInt8 = 0x0d
    public static let arpPatternDumpRequest: UInt8 = 0x34
    public static let extControlDumpRequest: UInt8 = 0x1e
    public static let allDumpRequest: UInt8 = 0x0f
    public static let programWriteRequest: UInt8 = 0x11
    public static let combinationWriteRequest: UInt8 = 0x1a
    public static let multiWriteRequest: UInt8 = 0x17
    // dumps (both directions)
    public static let currentProgramDump: UInt8 = 0x40
    public static let programDump: UInt8 = 0x4c
    public static let currentCombinationDump: UInt8 = 0x49
    public static let combinationDump: UInt8 = 0x4d
    public static let currentMultiDump: UInt8 = 0x4a
    public static let multiDump: UInt8 = 0x48
    public static let globalDump: UInt8 = 0x51
    public static let drumkitDump: UInt8 = 0x52
    public static let arpPatternDump: UInt8 = 0x69
    public static let extControlDump: UInt8 = 0x6e
    public static let allDump: UInt8 = 0x50
    public static let modeChange: UInt8 = 0x4e
    public static let parameterChange: UInt8 = 0x41
    public static let drumkitParameterChange: UInt8 = 0x53
    public static let arpPatternParameterChange: UInt8 = 0x6d
    public static let extControlParameterChange: UInt8 = 0x6f
    // replies (synth -> host)
    public static let modeAndState: UInt8 = 0x42
    public static let formatError: UInt8 = 0x26
    public static let loadCompleted: UInt8 = 0x23
    public static let loadError: UInt8 = 0x24
    public static let writeError: UInt8 = 0x22
    public static let writeCompleted: UInt8 = 0x21
}

// MARK: - *5 packing: 7 internal bytes <-> 8 MIDI bytes. First MIDI byte carries bit7 of the next 7 (bit0 = first).

public func packedLength(_ internalLen: Int) -> Int {
    let full = internalLen / 7, rem = internalLen % 7
    return full * 8 + (rem != 0 ? rem + 1 : 0)
}

public func internalLength(_ midiLen: Int) throws -> Int {
    let full = midiLen / 8, rem = midiLen % 8
    if rem == 1 { throw SysexError("invalid packed length \(midiLen) (dangling MSB byte)") }
    return full * 7 + (rem != 0 ? rem - 1 : 0)
}

public func pack7(_ data: [UInt8]) -> [UInt8] {
    var out = [UInt8](); out.reserveCapacity(packedLength(data.count))
    var i = 0
    while i < data.count {
        let n = min(7, data.count - i)
        var msbs: UInt8 = 0
        for k in 0..<n { msbs |= ((data[i + k] >> 7) & 1) << UInt8(k) }
        out.append(msbs)
        for k in 0..<n { out.append(data[i + k] & 0x7f) }
        i += n
    }
    return out
}

public func unpack7(_ midi: ArraySlice<UInt8>) throws -> [UInt8] {
    var out = [UInt8](); out.reserveCapacity(try internalLength(midi.count))
    var i = midi.startIndex
    while i < midi.endIndex {
        let n = min(7, midi.endIndex - i - 1)
        let msbs = midi[i]
        if msbs & 0x80 != 0 { throw SysexError("non-7-bit byte at \(i - midi.startIndex)") }
        for k in 0..<n {
            let b = midi[i + 1 + k]
            if b & 0x80 != 0 { throw SysexError("non-7-bit byte at \(i + 1 + k - midi.startIndex)") }
            out.append(b | (((msbs >> UInt8(k)) & 1) << 7))
        }
        i += 8
    }
    return out
}

public func unpack7(_ midi: [UInt8]) throws -> [UInt8] { try unpack7(midi[...]) }

// MARK: - *19 parameter-change value: 14-bit, split 7/7, range -8192...8191

public func encodeValue(_ v: Int) throws -> (UInt8, UInt8) {
    if v < -8192 || v > 8191 { throw SysexError("value \(v) out of 14-bit signed range") }
    let u = v & 0x3fff
    return (UInt8((u >> 7) & 0x7f), UInt8(u & 0x7f))
}

public func decodeValue(_ msb: UInt8, _ lsb: UInt8) -> Int {
    let u = (Int(msb & 0x7f) << 7) | Int(lsb & 0x7f)
    return u & 0x2000 != 0 ? u - 0x4000 : u
}

// MARK: - Framing

public struct Frame: Equatable {
    public var channel: Int
    public var fn: UInt8
    /// everything between the function byte and F7, still MIDI-packed
    public var body: [UInt8]
}

public func frame(_ channel: Int, _ fn: UInt8, _ body: [UInt8] = []) throws -> [UInt8] {
    if channel < 0 || channel > 15 { throw SysexError("bad channel \(channel)") }
    for (i, b) in body.enumerated() where b & 0x80 != 0 { throw SysexError("body byte \(5 + i) not 7-bit") }
    var out: [UInt8] = [0xf0, korgID, 0x30 | UInt8(channel), x50Family, fn]
    out.reserveCapacity(5 + body.count + 1)
    out += body
    out.append(0xf7)
    return out
}

public func parseFrame(_ msg: [UInt8]) throws -> Frame {
    guard msg.count >= 6, msg.first == 0xf0, msg.last == 0xf7 else { throw SysexError("not a complete SysEx message") }
    guard msg[1] == korgID else { throw SysexError("not a Korg message") }
    guard msg[2] & 0xf0 == 0x30 else { throw SysexError("unexpected format byte") }
    guard msg[3] == x50Family else { throw SysexError("unexpected family byte 0x\(String(msg[3], radix: 16))") }
    return Frame(channel: Int(msg[2] & 0x0f), fn: msg[4], body: Array(msg[5..<(msg.count - 1)]))
}

// MARK: - Dump messages

public enum DumpKind: String, Equatable {
    case currentProgram, program, currentCombination, combination, currentMulti, multi
    case global, drumkit, arpPattern, extControl, all
}

public struct DumpSpec {
    public let kind: DumpKind
    public let fn: UInt8
    /// bytes between the function byte and the packed data
    public let headerLen: Int
    public let table: Int?
}

public let dumpSpecs: [DumpSpec] = [
    DumpSpec(kind: .currentProgram, fn: Fn.currentProgramDump, headerLen: 1, table: 1),
    DumpSpec(kind: .program, fn: Fn.programDump, headerLen: 3, table: 1),
    DumpSpec(kind: .currentCombination, fn: Fn.currentCombinationDump, headerLen: 1, table: 2),
    DumpSpec(kind: .combination, fn: Fn.combinationDump, headerLen: 3, table: 2),
    DumpSpec(kind: .currentMulti, fn: Fn.currentMultiDump, headerLen: 1, table: 3),
    DumpSpec(kind: .multi, fn: Fn.multiDump, headerLen: 3, table: 3),
    DumpSpec(kind: .global, fn: Fn.globalDump, headerLen: 1, table: 4),
    DumpSpec(kind: .drumkit, fn: Fn.drumkitDump, headerLen: 3, table: 7),
    DumpSpec(kind: .arpPattern, fn: Fn.arpPatternDump, headerLen: 3, table: 8),
    DumpSpec(kind: .extControl, fn: Fn.extControlDump, headerLen: 3, table: 10),
    DumpSpec(kind: .all, fn: Fn.allDump, headerLen: 2, table: nil),
]
let dumpSpecByFn: [UInt8: DumpSpec] = Dictionary(uniqueKeysWithValues: dumpSpecs.map { ($0.fn, $0) })

public struct Dump: Equatable {
    public var kind: DumpKind
    public var channel: Int
    public var fn: UInt8
    /// raw header bytes after the function byte — kept verbatim for bit-exact re-emit
    public var header: [UInt8]
    /// unpacked internal data (what TABLE 1-10 byte offsets index into)
    public var data: [UInt8]
    public init(kind: DumpKind, channel: Int, fn: UInt8, header: [UInt8], data: [UInt8]) {
        self.kind = kind; self.channel = channel; self.fn = fn; self.header = header; self.data = data
    }
}

public func isDumpFn(_ fn: UInt8) -> Bool { dumpSpecByFn[fn] != nil }

public func parseDump(_ msg: [UInt8]) throws -> Dump {
    let f = try parseFrame(msg)
    guard let spec = dumpSpecByFn[f.fn] else { throw SysexError("function 0x\(String(f.fn, radix: 16)) is not a dump") }
    guard f.body.count >= spec.headerLen else { throw SysexError("dump shorter than its header") }
    return Dump(kind: spec.kind, channel: f.channel, fn: f.fn,
                header: Array(f.body[0..<spec.headerLen]),
                data: try unpack7(f.body[spec.headerLen...]))
}

public func buildDump(channel: Int, fn: UInt8, header: [UInt8], data: [UInt8]) throws -> [UInt8] {
    guard let spec = dumpSpecByFn[fn] else { throw SysexError("function 0x\(String(fn, radix: 16)) is not a dump") }
    guard header.count == spec.headerLen else { throw SysexError("wrong header length for function") }
    return try frame(channel, fn, header + pack7(data))
}

public func buildDump(_ d: Dump) throws -> [UInt8] { try buildDump(channel: d.channel, fn: d.fn, header: d.header, data: d.data) }

/// Split a raw byte stream (e.g. a .syx file) into complete F0..F7 messages.
public func splitSyx(_ bytes: [UInt8]) -> [[UInt8]] {
    var out: [[UInt8]] = []
    var start = -1
    for i in 0..<bytes.count {
        if bytes[i] == 0xf0 { start = i }
        else if bytes[i] == 0xf7 && start >= 0 { out.append(Array(bytes[start...i])); start = -1 }
    }
    return out
}

// MARK: - Request / command builders

/// 'Kind and Bank' byte used by program/combination requests: 00kk 00bb.
private func kb(_ kind: Int, _ bank: Int) -> UInt8 { UInt8(((kind & 3) << 4) | (bank & 7)) }
private func b7(_ v: Int) -> UInt8 { UInt8(v & 0x7f) }

public enum Req {
    public static func modeState(_ ch: Int) throws -> [UInt8] { try frame(ch, Fn.modeStateRequest) }
    public static func currentProgram(_ ch: Int) throws -> [UInt8] { try frame(ch, Fn.currentProgramDumpRequest, [0]) }
    /// kind 0 = all programs, 1 = one bank, 2 = one program
    public static func program(_ ch: Int, kind: Int, bank: Int, program: Int) throws -> [UInt8] {
        try frame(ch, Fn.programDumpRequest, [kb(kind, bank), b7(program), 0])
    }
    public static func currentCombination(_ ch: Int) throws -> [UInt8] { try frame(ch, Fn.currentCombinationDumpRequest, [0]) }
    public static func combination(_ ch: Int, kind: Int, bank: Int, no: Int) throws -> [UInt8] {
        try frame(ch, Fn.combinationDumpRequest, [kb(kind, bank), b7(no), 0])
    }
    public static func currentMulti(_ ch: Int) throws -> [UInt8] { try frame(ch, Fn.currentMultiDumpRequest, [0]) }
    public static func multi(_ ch: Int, one: Bool, no: Int) throws -> [UInt8] { try frame(ch, Fn.multiDumpRequest, [one ? 1 : 0, b7(no), 0]) }
    public static func global(_ ch: Int) throws -> [UInt8] { try frame(ch, Fn.globalDumpRequest, [0]) }
    public static func drumkit(_ ch: Int, one: Bool, no: Int) throws -> [UInt8] {
        try frame(ch, Fn.drumkitDumpRequest, [one ? 1 : 0, UInt8(no & 0x3f), 0])
    }
    public static func arpPattern(_ ch: Int, one: Bool, no: Int) throws -> [UInt8] {
        try frame(ch, Fn.arpPatternDumpRequest, [one ? 0x40 : 0, UInt8((no >> 7) & 1), b7(no)])
    }
    public static func extControl(_ ch: Int, one: Bool, no: Int) throws -> [UInt8] {
        try frame(ch, Fn.extControlDumpRequest, [one ? 1 : 0, 0, UInt8(no & 0x3f)])
    }
    public static func all(_ ch: Int) throws -> [UInt8] { try frame(ch, Fn.allDumpRequest, [0]) }
}

/// WRITE requests copy the edit buffer into synth memory. The app never sends these without explicit user action.
public enum WriteReq {
    public static func program(_ ch: Int, bank: Int, no: Int) throws -> [UInt8] { try frame(ch, Fn.programWriteRequest, [UInt8(bank & 7), b7(no)]) }
    public static func combination(_ ch: Int, bank: Int, no: Int) throws -> [UInt8] { try frame(ch, Fn.combinationWriteRequest, [UInt8(bank & 3), b7(no)]) }
    public static func multi(_ ch: Int, no: Int) throws -> [UInt8] { try frame(ch, Fn.multiWriteRequest, [0, b7(no)]) }
}

/// *18
public enum Mode: UInt8, CaseIterable {
    case combiPlay = 0, combiEdit = 1, progPlay = 2, progEdit = 3, multi = 4, global = 6
}

public func modeChange(_ ch: Int, _ mode: Mode) throws -> [UInt8] { try frame(ch, Fn.modeChange, [mode.rawValue]) }

/// (28) PARAMETER CHANGE — mode + 2-byte ID + 2-byte SUB ID + value.
public func parameterChange(_ ch: Int, mode: Mode, id: Int, sub: Int, value: Int) throws -> [UInt8] {
    let (vm, vl) = try encodeValue(value)
    return try frame(ch, Fn.parameterChange, [mode.rawValue, b7(id >> 7), b7(id), b7(sub >> 7), b7(sub), vm, vl])
}

/// (29) DRUMKIT PARAMETER CHANGE
public func drumkitParameterChange(_ ch: Int, kit: Int, index: Int, param: Int, value: Int) throws -> [UInt8] {
    let (vm, vl) = try encodeValue(value)
    return try frame(ch, Fn.drumkitParameterChange, [UInt8(kit & 0x3f), b7(index), b7(param >> 7), b7(param), vm, vl])
}

/// (30) ARPEGGIO PATTERN PARAMETER CHANGE — the spec puts the parameter number in the *MSB* byte.
public func arpParameterChange(_ ch: Int, pattern: Int, step: Int, tone: Int, param: Int, value: Int) throws -> [UInt8] {
    let (vm, vl) = try encodeValue(value)
    return try frame(ch, Fn.arpPatternParameterChange, [0, UInt8((pattern >> 7) & 1), b7(pattern), b7(step), b7(tone), b7(param), 0, vm, vl])
}

/// (31) EXT.CONTROL PARAMETER CHANGE
public func extParameterChange(_ ch: Int, setup: Int, param: Int, value: Int) throws -> [UInt8] {
    let (vm, vl) = try encodeValue(value)
    return try frame(ch, Fn.extControlParameterChange, [UInt8(setup & 0x3f), b7(param >> 7), b7(param), vm, vl])
}

// MARK: - Replies

public enum Reply: Equatable {
    case ack
    case writeOk
    case loadError(code: Int, reason: String)
    case writeError(code: Int, reason: String)
    case formatError(code: Int, reason: String)
}

private let loadErr: [Int: String] = [0: "destination memory is protected", 1: "destination bank/program/parameter does not exist", 2: "wrong mode", 3: "memory overflow", 0x40: "other error"]
private let writeErr: [Int: String] = [0: "destination memory is protected", 1: "destination bank/program does not exist", 2: "wrong mode", 0x40: "other error"]
private let fmtErr: [Int: String] = [0: "received data length is wrong", 1: "function code not registered", 0x40: "other error"]

public func parseReply(_ msg: [UInt8]) throws -> Reply? {
    let f = try parseFrame(msg)
    let code = Int(f.body.first ?? 0)
    switch f.fn {
    case Fn.loadCompleted: return .ack
    case Fn.writeCompleted: return .writeOk
    case Fn.loadError: return .loadError(code: code, reason: loadErr[code] ?? "code \(code)")
    case Fn.writeError: return .writeError(code: code, reason: writeErr[code] ?? "code \(code)")
    case Fn.formatError: return .formatError(code: code, reason: fmtErr[code] ?? "code \(code)")
    default: return nil
    }
}
