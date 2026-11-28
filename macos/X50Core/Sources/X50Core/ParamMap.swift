import Foundation

/// Turns edits into PARAMETER CHANGE messages (function 0x41) using the addresses in the generated spec.
/// PARAMETER CHANGE only ever touches the synth's edit buffer; nothing here can modify stored memory.
public enum ParamMap {
    /// The front-panel mode a PARAMETER CHANGE for this kind must be sent in.
    public static func editMode(for kind: PatchKind) -> Mode? {
        switch kind {
        case .program: .progEdit
        case .combination: .combiEdit
        case .multi: .multi
        default: nil
        }
    }

    /// Timbre/track number encodings used by indexed IDs (spec: "n/nn : Timbre No. 01~08 / 12~19", multi "01~10 / 2B~3A").
    private static func indexedBase(_ kind: PatchKind, _ idx: String) -> Int {
        switch (kind, idx) {
        case (.combination, "n"): 0x01
        case (.combination, _): 0x12
        case (.multi, "n"): 0x01
        default: 0x2B
        }
    }

    /// (id, sub) for a field, or nil when the spec gives it no parameter-change address.
    public static func address(_ kind: PatchKind, _ f: ParamField) -> (id: Int, sub: Int)? {
        guard editMode(for: kind) != nil, !f.isMicroXOnly, let p = f.para else { return nil }
        switch p {
        case .fixed(let a): return a.count == 2 ? (a[0], a[1]) : nil
        case .indexed(let idx, let sub, let index): return (indexedBase(kind, idx) + index, sub)
        }
    }

    private struct Tables {
        /// byte -> parameters covering any bit of it
        var byteFields: [[ParamField]]
        /// effect slot -> (block para id)
        var blockId: [FxSlot: Int]
    }
    nonisolated(unsafe) private static var cache: [PatchKind: Tables] = [:]
    private static let lock = NSLock()

    private static func tables(_ kind: PatchKind) -> Tables {
        lock.lock(); defer { lock.unlock() }
        if let t = cache[kind] { return t }
        let table = Spec.shared.table(kind.table)
        var byteFields = [[ParamField]](repeating: [], count: table.size)
        var blocks: [FxSlot: Int] = [:]
        for f in table.fields {
            switch f {
            case .param(let p):
                let n = max(p.nbytes ?? 1, 1)
                for b in p.byte..<(p.byte + n) where b < table.size { byteFields[b].append(p) }
            case .span(let s):
                if s.kind == "fx", let id = s.paraId, let slot = FxSlot.allCases.first(where: { $0.base == s.byte }) { blocks[slot] = id }
            }
        }
        let t = Tables(byteFields: byteFields, blockId: blocks)
        cache[kind] = t
        return t
    }

    public static func value(_ f: ParamField, in data: [UInt8]) -> Int {
        let raw = getRaw(data, f)
        return f.isSigned ? toSigned(raw, width: f.bitWidth) : raw
    }

    /// Parameter-change messages that reproduce `edits` on a synth whose edit buffer equals the pre-edit data.
    /// `data` is the buffer *after* the edits. Returns nil when any edited byte has no address (name, sample numbers,
    /// reserved bytes…), in which case the caller must send the whole edit buffer instead.
    public static func messages(kind: PatchKind, edits: [ByteEdit], data: [UInt8], channel: Int = 0) throws -> [[UInt8]]? {
        guard let mode = editMode(for: kind) else { return nil }
        let t = tables(kind)
        var sentFields = Set<String>()
        var out: [[UInt8]] = []
        // the buffer as it was before the edits, so only fields whose own value changed are re-sent
        var before = data
        for e in edits where e.offset < before.count { before[e.offset] = e.before }
        for e in edits {
            // Effect parameter blocks: addressed by the parameter's own SUB ID, with its whole (possibly multi-byte) value.
            if let slot = FxSlot.allCases.first(where: { e.offset >= $0.base && e.offset < $0.base + 16 }) {
                guard let id = t.blockId[slot], let def = Effects.get(Int(data[slot.typeByte])) else { return nil }
                let covering = def.params.filter { p in p.slices.contains { slot.base + $0.ofs == e.offset } }
                if covering.isEmpty { return nil }
                for p in covering {
                    let key = "fx:\(slot.rawValue):\(p.sub)"
                    if sentFields.insert(key).inserted {
                        out.append(try parameterChange(channel, mode: mode, id: id, sub: p.sub, value: readEffectParam(data, base: slot.base, p)))
                    }
                }
                continue
            }
            guard t.byteFields[e.offset].contains(where: { address(kind, $0) != nil }) else { return nil }
            // a byte can hold several bit fields: send exactly those whose value changed
            for f in t.byteFields[e.offset] {
                guard let a = address(kind, f), value(f, in: before) != value(f, in: data) else { continue }
                let key = "\(f.byte):\(f.bits?[0] ?? -1):\(f.nbytes ?? 1):\(a.id):\(a.sub)"
                if sentFields.insert(key).inserted {
                    out.append(try parameterChange(channel, mode: mode, id: a.id, sub: a.sub, value: value(f, in: data)))
                }
            }
        }
        return out
    }
}
