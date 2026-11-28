import Foundation

/// Patches, libraries and .syx import/export (port of src/core/model.ts).

public enum PatchKind: String, CaseIterable, Hashable {
    case program, combination, multi, drumkit, arpPattern, extControl, global
    public var table: TableName {
        switch self {
        case .program: .program; case .combination: .combination; case .multi: .multi; case .drumkit: .drumkit
        case .arpPattern: .arpPattern; case .extControl: .extControl; case .global: .global
        }
    }
    public var label: String {
        switch self {
        case .program: "Program"; case .combination: "Combination"; case .multi: "Multi"; case .drumkit: "Drum kit"
        case .arpPattern: "Arpeggio pattern"; case .extControl: "Ext. control setup"; case .global: "Global"
        }
    }
    /// slots of this kind on the X50 (programs A-D, combinations A-C; bank E is microX only)
    public var slotCount: Int {
        switch self {
        case .program: 512; case .combination: 384; case .multi: 128; case .drumkit: 40
        case .arpPattern: 251; case .extControl: 64; case .global: 1
        }
    }
    public var tableSize: Int { Spec.shared.table(table).size }
    public var hasName: Bool { self != .global }
}

public let bankSize = 128
public let nameLength = 16

/// One storable object. `index` is the flat slot number inside its kind (program 130 = bank B 002),
/// or `nil` for the synth's edit buffer ("current" dumps).
public struct Patch: Equatable {
    public var kind: PatchKind
    public var index: Int?
    public var data: [UInt8]
    public init(kind: PatchKind, index: Int? = nil, data: [UInt8]? = nil) throws {
        if let d = data, d.count != kind.tableSize { throw SysexError("\(kind.rawValue) needs \(kind.tableSize) bytes, got \(d.count)") }
        self.kind = kind; self.index = index; self.data = data ?? [UInt8](repeating: 0, count: kind.tableSize)
    }
    init(unchecked kind: PatchKind, index: Int?, data: [UInt8]) { self.kind = kind; self.index = index; self.data = data }

    public var name: String {
        guard kind.hasName else { return kind.label }
        var s = ""
        for i in 0..<nameLength { let c = data[i]; s.append(c >= 0x20 && c < 0x7f ? Character(UnicodeScalar(c)) : "?") }
        while s.last == " " { s.removeLast() }
        return s
    }
}

/// Names are printable ASCII, space padded to 16 characters.
public func encodeName(_ name: String) throws -> [UInt8] {
    var out = [UInt8](repeating: 0x20, count: nameLength)
    for (i, ch) in name.unicodeScalars.prefix(nameLength).enumerated() {
        guard ch.value >= 0x20 && ch.value <= 0x7e else { throw RangeError("name character \(String(ch).debugDescription) is not printable ASCII") }
        out[i] = UInt8(ch.value)
    }
    return out
}

/// "A000"-style label for programs and combinations; plain number for the rest.
public func slotLabel(_ kind: PatchKind, _ index: Int?) -> String {
    guard let index else { return "edit buffer" }
    if kind == .program || kind == .combination {
        let bank = Array("ABCDE")[index / bankSize]
        return "\(bank)\(String(format: "%03d", index % bankSize))"
    }
    return String(format: "%03d", index)
}

// MARK: - dump <-> patches

private func banks(_ k: PatchKind) -> Int { k == .program ? 4 : 3 }

/// Split one parsed dump into patches. Bank/all dumps become one patch per slot.
public func patchesFromDump(_ d: Dump) throws -> [Patch] {
    func one(_ kind: PatchKind, _ index: Int?) throws -> [Patch] {
        let sz = kind.tableSize
        guard d.data.count == sz else { throw SysexError("\(d.kind.rawValue) dump is \(d.data.count) bytes, expected \(sz)") }
        return [Patch(unchecked: kind, index: index, data: d.data)]
    }
    func many(_ kind: PatchKind, _ start: Int, _ expect: Int?) throws -> [Patch] {
        let sz = kind.tableSize
        guard d.data.count % sz == 0, !d.data.isEmpty else { throw SysexError("\(d.kind.rawValue) dump length \(d.data.count) is not a multiple of \(sz)") }
        let n = d.data.count / sz
        if let e = expect, n != e { throw SysexError("\(d.kind.rawValue) dump holds \(n) slots, expected \(e)") }
        guard start + n <= kind.slotCount else { throw SysexError("\(d.kind.rawValue) dump runs past the last \(kind.rawValue) slot") }
        return (0..<n).map { Patch(unchecked: kind, index: start + $0, data: Array(d.data[($0 * sz)..<(($0 + 1) * sz)])) }
    }
    let h = d.header.map { Int($0) }
    switch d.kind {
    case .currentProgram: return try one(.program, nil)
    case .currentCombination: return try one(.combination, nil)
    case .currentMulti: return try one(.multi, nil)
    case .global: return try one(.global, 0)
    case .program, .combination:
        let kind: PatchKind = d.kind == .program ? .program : .combination
        let k = (h[1] >> 4) & 3, bank = h[1] & 7, no = h[2]
        guard bank < banks(kind) else { throw SysexError("\(kind.rawValue) bank \(bank) does not exist on the X50") }
        switch k {
        case 0: return try many(kind, 0, kind.slotCount)
        case 1: return try many(kind, bank * bankSize, bankSize)
        case 2: return try many(kind, bank * bankSize + no, 1)
        default: throw SysexError("\(kind.rawValue) dump has unknown kind \(k)")
        }
    case .multi: return h[0] == 0 ? try many(.multi, 0, PatchKind.multi.slotCount) : try many(.multi, h[1], 1)
    case .drumkit: return h[0] == 0 ? try many(.drumkit, 0, PatchKind.drumkit.slotCount) : try many(.drumkit, h[1], 1)
    case .arpPattern: return (h[0] & 0x40) == 0 ? try many(.arpPattern, 0, PatchKind.arpPattern.slotCount) : try many(.arpPattern, (h[1] << 7) | h[2], 1)
    case .extControl: return h[0] == 0 ? try many(.extControl, 0, PatchKind.extControl.slotCount) : try many(.extControl, h[2], 1)
    case .all: return try splitAll(d.data)
    }
}

/// X50 All-Data layout (verified on hardware): global, drumkits, arp patterns, combinations, programs, multis.
/// Ext.Control setups are *not* included on the X50 (microX only).
public let allLayout: [PatchKind] = [.global, .drumkit, .arpPattern, .combination, .program, .multi]
public var allSize: Int { allLayout.reduce(0) { $0 + $1.slotCount * $1.tableSize } }

private func splitAll(_ data: [UInt8]) throws -> [Patch] {
    guard data.count == allSize else { throw SysexError("All-Data dump is \(data.count) bytes, X50 layout needs \(allSize)") }
    var out: [Patch] = []
    var pos = 0
    for kind in allLayout {
        let sz = kind.tableSize
        for i in 0..<kind.slotCount { out.append(Patch(unchecked: kind, index: i, data: Array(data[pos..<(pos + sz)]))); pos += sz }
    }
    return out
}

private func need(_ i: Int?) throws -> Int {
    guard let i else { throw SysexError("this kind has no edit buffer; it needs a slot number") }
    return i
}

/// Encode one patch as a single-object dump message (the format the synth sends for "1 program" etc.).
/// NOTE: if *sent to the synth* this loads/overwrites data — export and file saving only use it as a byte format.
public func dumpFromPatch(_ p: Patch, channel: Int = 0) throws -> [UInt8] {
    let i = p.index
    let bank = i.map { $0 / bankSize } ?? 0, no = i.map { $0 % bankSize } ?? 0
    func mk(_ fn: UInt8, _ header: [Int]) throws -> [UInt8] { try buildDump(channel: channel, fn: fn, header: header.map { UInt8($0) }, data: p.data) }
    switch p.kind {
    case .program: return i == nil ? try mk(Fn.currentProgramDump, [0]) : try mk(Fn.programDump, [0, (2 << 4) | bank, no])
    case .combination: return i == nil ? try mk(Fn.currentCombinationDump, [0]) : try mk(Fn.combinationDump, [0, (2 << 4) | bank, no])
    case .multi: return i == nil ? try mk(Fn.currentMultiDump, [0]) : try mk(Fn.multiDump, [1, i!, 0])
    case .drumkit: return try mk(Fn.drumkitDump, [1, try need(i), 0])
    case .arpPattern: let n = try need(i); return try mk(Fn.arpPatternDump, [0x40, n >> 7, n & 0x7f])
    case .extControl: return try mk(Fn.extControlDump, [1, 0, try need(i)])
    case .global: return try mk(Fn.globalDump, [0])
    }
}

/// Build one ALL DATA dump (what the X50 sends for a full backup) from a complete library.
/// Throws if any slot of the X50 layout is missing — a partial All-Data dump would corrupt the synth.
public func exportAllData(_ lib: Library, channel: Int = 0) throws -> [UInt8] {
    var data: [UInt8] = []
    data.reserveCapacity(allSize)
    for kind in allLayout {
        for i in 0..<kind.slotCount {
            guard let p = lib.get(kind, kind == .global ? 0 : i) ?? lib.get(kind, nil) else { throw SysexError("library is missing \(slotLabel(kind, i)) — cannot build a full backup") }
            data += p.data
        }
    }
    guard let spec = dumpSpecByFn[Fn.allDump] else { throw SysexError("no all-data dump format") }
    return try buildDump(channel: channel, fn: Fn.allDump, header: [UInt8](repeating: 0, count: spec.headerLen), data: data)
}

/// True when the library holds every slot a full backup needs.
public func isCompleteBackup(_ lib: Library) -> Bool {
    allLayout.allSatisfy { k in (0..<k.slotCount).allSatisfy { lib.has(k, k == .global ? 0 : $0) || (k == .global && lib.has(k, nil)) } }
}

// MARK: - .syx files

public struct ImportResult {
    public var patches: [Patch]
    /// messages that were valid SysEx but not X50 dumps (requests, acks, other manufacturers)
    public var skipped: [(index: Int, reason: String)]
}

/// Read a .syx file / byte stream into patches. Later copies of a slot replace earlier ones.
public func importSyx(_ bytes: [UInt8]) throws -> ImportResult {
    let msgs = splitSyx(bytes)
    guard !msgs.isEmpty else { throw SysexError("no SysEx messages found in file") }
    var order: [String] = []
    var bySlot: [String: Patch] = [:]
    var skipped: [(index: Int, reason: String)] = []
    for (index, m) in msgs.enumerated() {
        let d: Dump
        do { d = try parseDump(m) } catch { skipped.append((index, "\(error)")); continue }
        for p in try patchesFromDump(d) {
            let key = "\(p.kind.rawValue):\(p.index.map(String.init) ?? "nil")"
            if bySlot[key] == nil { order.append(key) }
            bySlot[key] = p
        }
    }
    return ImportResult(patches: order.map { bySlot[$0]! }, skipped: skipped)
}

/// Serialise patches as concatenated single-object dumps — a standard .syx file.
public func exportSyx(_ patches: [Patch], channel: Int = 0) throws -> [UInt8] {
    try patches.flatMap { try dumpFromPatch($0, channel: channel) }
}

// MARK: - Library

public struct SlotRef: Equatable, Hashable { public let kind: PatchKind; public let index: Int? }

/// A set of patches addressed by (kind, slot): a backup, a file, or the contents of the synth.
public struct Library {
    private var slots: [SlotRef: Patch] = [:]
    public init(_ patches: [Patch] = []) { for p in patches { put(p) } }
    public mutating func put(_ p: Patch) { slots[SlotRef(kind: p.kind, index: p.index)] = p }
    public func get(_ kind: PatchKind, _ index: Int?) -> Patch? { slots[SlotRef(kind: kind, index: index)] }
    public func has(_ kind: PatchKind, _ index: Int?) -> Bool { get(kind, index) != nil }
    public func list(_ kind: PatchKind) -> [Patch] {
        slots.values.filter { $0.kind == kind && $0.index != nil }.sorted { $0.index! < $1.index! }
    }
    public var count: Int { slots.count }
    public var all: [Patch] { Array(slots.values) }

    /// Slots whose bytes differ from `baseline` (or exist only on one side).
    public func diff(_ baseline: Library) -> [SlotRef] {
        var out: [SlotRef] = []
        for k in Set(slots.keys).union(baseline.slots.keys) where slots[k] != baseline.slots[k] { out.append(k) }
        return out
    }
    public static func fromSyx(_ bytes: [UInt8]) throws -> Library { Library(try importSyx(bytes).patches) }
}
