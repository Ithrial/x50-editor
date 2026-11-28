import Foundation

/// One changed byte. Every edit — field, effect parameter, name, effect-type switch — reduces to these.
public struct ByteEdit: Equatable {
    public var offset: Int; public var before: UInt8; public var after: UInt8
    public init(offset: Int, before: UInt8, after: UInt8) { self.offset = offset; self.before = before; self.after = after }
    /// The byte edits that turn `before` into `after`.
    public static func diff(_ before: [UInt8], _ after: [UInt8]) -> [ByteEdit] {
        (0..<min(before.count, after.count)).filter { before[$0] != after[$0] }.map { ByteEdit(offset: $0, before: before[$0], after: after[$0]) }
    }
}

public enum ChangeSource { case edit, undo, redo, revert }

public struct Change {
    public var label: String
    public var edits: [ByteEdit]
    /// set when the change is one ParamField (lets a transport send a PARAMETER CHANGE)
    public var field: ParamField?
    /// set for an effect parameter / type change
    public var effectSlot: FxSlot?
    public var effectParam: EffectParam?
    public var effectTypeChanged: Bool = false
    public var source: ChangeSource
}

private struct Step { var label: String; var edits: [ByteEdit]; var key: String?; var at: Double }

/// Edits one patch in memory, with undo/redo. Knows nothing about MIDI: a transport subscribes to changes.
public final class PatchEditor {
    public private(set) var patch: Patch
    private var saved: Patch
    private var undoStack: [Step] = []
    private var redoStack: [Step] = []
    private var listeners: [Int: (Change) -> Void] = [:]
    private var nextListener = 0
    private let coalesceMs: Double
    private let maxHistory: Int
    private let now: () -> Double   // milliseconds

    public init(_ patch: Patch, coalesceMs: Double = 600, maxHistory: Int = 500, now: @escaping () -> Double = { Date().timeIntervalSince1970 * 1000 }) {
        self.patch = patch; self.saved = patch
        self.coalesceMs = coalesceMs; self.maxHistory = maxHistory; self.now = now
    }

    public var data: [UInt8] { patch.data }
    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var undoLabel: String? { undoStack.last?.label }
    public var redoLabel: String? { redoStack.last?.label }
    /// true when the data differs from the last saved/loaded state (undoing back to it clears this)
    public var dirty: Bool { patch != saved }

    /// Returns a closure that removes the subscription.
    @discardableResult
    public func subscribe(_ fn: @escaping (Change) -> Void) -> () -> Void {
        let id = nextListener; nextListener += 1
        listeners[id] = fn
        return { [weak self] in self?.listeners[id] = nil }
    }
    private func emit(_ c: Change) { for l in listeners.values { l(c) } }

    // MARK: reading

    /// Field value in natural units: signed fields are returned negative when appropriate.
    public func getField(_ f: ParamField) -> Int {
        let raw = getRaw(patch.data, f)
        return f.isSigned ? toSigned(raw, width: f.bitWidth) : raw
    }

    // MARK: editing

    /// Set a field by natural value. Throws RangeError if outside what the field's width can hold.
    @discardableResult
    public func setField(_ f: ParamField, _ value: Int, coalesce: Bool = false) throws -> Bool {
        let w = f.bitWidth, signed = f.isSigned
        let mn = signed ? -(1 << (w - 1)) : 0, mx = signed ? (1 << (w - 1)) - 1 : (1 << w) - 1
        if value < mn || value > mx { throw RangeError("\(f.name): \(value) outside \(mn)...\(mx)") }
        let prev = patch.data
        setRaw(&patch.data, f, signed ? fromSigned(value, width: w) : value)
        var c = Change(label: "Edit \(f.name)", edits: [], source: .edit); c.field = f
        return commit(prev, "Edit \(f.name)", coalesce ? "field:\(f.id):\(f.repeatIndex ?? 0)" : nil, c)
    }

    @discardableResult
    public func setEffectParam(_ slot: FxSlot, _ p: EffectParam, _ value: Int, coalesce: Bool = false) throws -> Bool {
        let prev = patch.data
        try writeEffectParam(&patch.data, base: slot.base, p, value)   // throws RangeError if illegal (data untouched)
        var c = Change(label: "", edits: [], source: .edit); c.effectSlot = slot; c.effectParam = p
        return commit(prev, "Edit \(slot.label): \(p.name)", coalesce ? "fx:\(slot.rawValue):\(p.sub)" : nil, c)
    }

    /// Switch an effect type. Korg doesn't publish default parameter sets, so parameters that would fall outside
    /// the new effect's legal range are reset (0 if legal, else the minimum) — never left invalid.
    @discardableResult
    public func setEffectType(_ slot: FxSlot, _ id: Int) throws -> Bool {
        guard id >= 0 && id <= Effects.count else { throw RangeError("effect type \(id) does not exist on the X50") }
        let prev = patch.data
        patch.data[slot.typeByte] = UInt8(id)
        for p in Effects.get(id)?.params ?? [] {
            let v = readEffectParam(patch.data, base: slot.base, p)
            if v < p.minValue || v > p.maxValue {
                try writeEffectParam(&patch.data, base: slot.base, p, (p.minValue <= 0 && 0 <= p.maxValue) ? 0 : p.minValue)
            }
        }
        var c = Change(label: "", edits: [], source: .edit); c.effectSlot = slot; c.effectTypeChanged = true
        return commit(prev, "Change \(slot.label) type", nil, c)
    }

    @discardableResult
    public func setName(_ name: String) throws -> Bool {
        let bytes = try encodeName(name)
        let prev = patch.data
        for i in 0..<nameLength { patch.data[i] = bytes[i] }
        return commit(prev, "Rename", "name", Change(label: "", edits: [], source: .edit))
    }

    /// Low-level: write raw bytes (used by tests and bulk operations).
    @discardableResult
    public func setBytes(_ offset: Int, _ bytes: [UInt8], label: String = "Edit bytes") throws -> Bool {
        guard offset >= 0, offset + bytes.count <= patch.data.count else { throw RangeError("byte range outside the patch") }
        let prev = patch.data
        for (i, b) in bytes.enumerated() { patch.data[offset + i] = b }
        return commit(prev, label, nil, Change(label: "", edits: [], source: .edit))
    }

    private func diffBytes(_ prev: [UInt8]) -> [ByteEdit] {
        var edits: [ByteEdit] = []
        for i in 0..<prev.count where prev[i] != patch.data[i] { edits.append(ByteEdit(offset: i, before: prev[i], after: patch.data[i])) }
        return edits
    }

    private func commit(_ prev: [UInt8], _ label: String, _ key: String?, _ template: Change) -> Bool {
        let edits = diffBytes(prev)
        if edits.isEmpty { return false }
        let t = now()
        if let key, let top = undoStack.last, top.key == key, t - top.at <= coalesceMs, redoStack.isEmpty {
            // merge: keep the earliest `before` for each byte, drop bytes that returned to their original value
            var m: [Int: ByteEdit] = Dictionary(uniqueKeysWithValues: top.edits.map { ($0.offset, $0) })
            for e in edits { m[e.offset] = m[e.offset].map { ByteEdit(offset: e.offset, before: $0.before, after: e.after) } ?? e }
            let merged = m.values.filter { $0.before != $0.after }.sorted { $0.offset < $1.offset }
            if merged.isEmpty { undoStack.removeLast() }
            else { undoStack[undoStack.count - 1].edits = merged; undoStack[undoStack.count - 1].at = t }
        } else {
            undoStack.append(Step(label: label, edits: edits, key: key, at: t))
            if undoStack.count > maxHistory { undoStack.removeFirst() }
        }
        redoStack.removeAll()
        var c = template; c.label = label; c.edits = edits; c.source = .edit
        emit(c)
        return true
    }

    // MARK: history

    @discardableResult
    public func undo() -> Bool {
        guard let s = undoStack.popLast() else { return false }
        let inv = s.edits.map { ByteEdit(offset: $0.offset, before: $0.after, after: $0.before) }
        for e in inv { patch.data[e.offset] = e.after }
        redoStack.append(s)
        emit(Change(label: "Undo \(s.label)", edits: inv, source: .undo))
        return true
    }

    @discardableResult
    public func redo() -> Bool {
        guard var s = redoStack.popLast() else { return false }
        for e in s.edits { patch.data[e.offset] = e.after }
        s.key = nil   // a redone step never coalesces with later edits
        undoStack.append(s)
        emit(Change(label: "Redo \(s.label)", edits: s.edits, source: .redo))
        return true
    }

    /// Mark the current data as saved (clears `dirty`). History is kept.
    public func markSaved() { saved = patch }

    /// Return to the last saved state as a single undoable step.
    @discardableResult
    public func revert() -> Bool {
        let prev = patch.data
        patch.data = saved.data
        let edits = diffBytes(prev)
        if edits.isEmpty { return false }
        undoStack.append(Step(label: "Revert", edits: edits, key: nil, at: now()))
        redoStack.removeAll()
        emit(Change(label: "Revert", edits: edits, source: .revert))
        return true
    }
}
