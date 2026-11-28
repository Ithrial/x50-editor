import Foundation
import X50Core

// x50hw — drives a real X50 to prove the Swift transport and parameter map.
//   x50hw ports                list MIDI ports
//   x50hw verify [--all]       edit-buffer round trips (sampled, or every field with --all)
// SAFE BY DESIGN: only PARAMETER CHANGE and edit-buffer dumps are sent. No WRITE request exists in this tool.
// The original edit buffers and front-panel mode are restored at the end (and on error).

setvbuf(stdout, nil, _IONBF, 0)
let args = Array(CommandLine.arguments.dropFirst())

func hexs(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined(separator: " ") }

func diffOffsets(_ a: [UInt8], _ b: [UInt8]) -> [Int] { (0..<min(a.count, b.count)).filter { a[$0] != b[$0] } }

func describe(_ kind: PatchKind, _ offs: [Int]) -> String {
    let t = Spec.shared.table(kind.table)
    return offs.prefix(8).map { o in
        let names = t.params.filter { f in o >= f.byte && o < f.byte + max(f.nbytes ?? 1, 1) }.map { "\($0.section)/\($0.name)" }
        return "byte \(o)\(names.isEmpty ? "" : " (" + names.joined(separator: ", ") + ")")"
    }.joined(separator: "; ") + (offs.count > 8 ? " …+\(offs.count - 8)" : "")
}

/// A different legal raw value for the field (nil when none exists).
func otherRaw(_ f: ParamField, current: Int) -> Int? {
    let maxRaw = (1 << f.bitWidth) - 1
    for c in [current + 1, current - 1, current + 2, current - 2, 0, 1, maxRaw] where c >= 0 && c <= maxRaw && c != current && fieldValueOk(f, c) { return c }
    return nil
}
func natural(_ f: ParamField, raw: Int) -> Int { f.isSigned ? toSigned(raw, width: f.bitWidth) : raw }

struct Tally { var ok = 0, noAddress = 0, skipped = 0, refused = 0 }
struct Finding { var label: String; var detail: String }

/// Probe = apply one edit in the editor, send the matching PARAMETER CHANGE(s), read the synth back, compare.
/// The whole buffer is reloaded from the baseline afterwards, so every probe starts from identical state.
func verifyKind(_ dev: X50Device, _ kind: PatchKind, all: Bool) async throws -> Patch {
    guard let mode = ParamMap.editMode(for: kind) else { throw DeviceError("no edit mode for \(kind)") }
    try await dev.setMode(mode)
    let original = try await dev.readCurrent(kind)
    print("\n=== \(kind.rawValue): edit buffer \"\(original.name)\" (\(original.data.count) bytes)\(original.data == (try baseline(kind)).data ? ", identical to pristine capture" : ", differs from pristine capture")")
    let ed = PatchEditor(original, coalesceMs: 0)
    var t = Tally()
    var failed: [Finding] = [], side: [Finding] = []

    func probe(_ label: String, target: Range<Int>, apply: () throws -> Bool) async throws {
        let before = ed.data
        guard (try? apply()) == true else { t.skipped += 1; return }
        let expected = ed.data
        defer { ed.undo() }
        if trace { print("  probe \(label)") }
        guard let msgs = try ParamMap.messages(kind: kind, edits: ByteEdit.diff(before, expected), data: expected), !msgs.isEmpty else { t.noAddress += 1; return }
        do { try await dev.sendParameterChanges(msgs) } catch {
            t.refused += 1; failed.append(Finding(label: label, detail: "\(error)"))
            try await dev.sendEditBuffer(original); return
        }
        let now = try await dev.readCurrent(kind)
        let d = diffOffsets(now.data, expected)
        if d.isEmpty { t.ok += 1 }
        else if d.contains(where: { target.contains($0) }) {
            // the whole-buffer load is the fallback the app uses: does it deliver what the single parameter change did not?
            var full = original; full.data = expected
            try await dev.sendEditBuffer(full)
            let again = try await dev.readCurrent(kind)
            let fd = diffOffsets(again.data, expected)
            if fd.isEmpty { fallbackOK += 1 } else { fallbackBad.append("\(label): \(describe(kind, fd))") }
            failed.append(Finding(label: label, detail: "synth did not take the value: \(describe(kind, d.filter { target.contains($0) })) sent \(msgs.map(hexs).joined(separator: " | ")) — wanted \(d.filter { target.contains($0) }.map { String(format: "%02x", expected[$0]) }) got \(d.filter { target.contains($0) }.map { String(format: "%02x", now.data[$0]) }) (was \(d.filter { target.contains($0) }.map { String(format: "%02x", before[$0]) }))")) }
        else { t.ok += 1; side.append(Finding(label: label, detail: "value taken, but the synth also changed \(d.count) other byte(s): \(describe(kind, d))")) }
        if now.data != original.data {
            try await dev.sendEditBuffer(original)
            let back = try await dev.readCurrent(kind)
            guard back.data == original.data else { throw DeviceError("could not restore the edit buffer after probing \(label) — stopping") }
        }
    }

    var seenSections = Set<String>()
    for f in Spec.shared.table(kind.table).params {
        guard ParamMap.address(kind, f) != nil else { t.noAddress += 1; continue }
        if !all { if seenSections.contains(f.section) { t.skipped += 1; continue }; seenSections.insert(f.section) }
        guard let nv = otherRaw(f, current: getRaw(ed.data, f)) else { t.skipped += 1; continue }
        let label = "\(f.section)/\(f.name)\(f.repeatIndex.map { "#\($0)" } ?? "") →\(nv)"
        if let only, !only.split(separator: ",").contains(where: { label.contains($0) }) { continue }
        try await probe(label, target: f.byte..<(f.byte + max(f.nbytes ?? 1, 1))) { try ed.setField(f, natural(f, raw: nv)) }
    }
    if kind != .global && only == nil {
        for slot in FxSlot.allCases {
            let id = Int(ed.data[slot.typeByte])
            guard let def = Effects.get(id) else { continue }
            for p in (all ? def.params : Array(def.params.prefix(3))) {
                let cur = readEffectParam(ed.data, base: slot.base, p)
                let nv = cur + 1 <= p.maxValue ? cur + 1 : cur - 1
                guard nv >= p.minValue, nv != cur else { continue }
                let cover = p.slices.map { slot.base + $0.ofs }
                try await probe("\(slot.label) \(def.name)/\(p.name) \(cur)→\(nv)", target: (cover.min()!)..<(cover.max()! + 1)) { try ed.setEffectParam(slot, p, nv) }
            }
        }
    }
    print("parameter probes ok \(t.ok), no PARAMETER CHANGE address \(t.noAddress), skipped \(t.skipped), refused \(t.refused)")
    print("FAILURES \(failed.count)\(failed.isEmpty ? "" : ":")"); for f in failed.prefix(maxFail) { print("  ✗ \(f.label): \(f.detail)") }
    print("SIDE EFFECTS (synth changes other bytes itself) \(side.count)\(side.isEmpty ? "" : ":")"); for f in side.prefix(maxFail) { print("  ~ \(f.label): \(f.detail)") }
    if failed.count > maxFail { print("  … \(failed.count - maxFail) more failures") }
    problemCount += failed.count
    if !failed.isEmpty { print("whole-buffer fallback: delivered \(fallbackOK) of \(fallbackOK + fallbackBad.count) failed edits"); for b in fallbackBad.prefix(10) { print("  fallback ✗ \(b)") } }
    fallbackOK = 0; fallbackBad = []
    return original
}
nonisolated(unsafe) var problemCount = 0
nonisolated(unsafe) var fallbackOK = 0
nonisolated(unsafe) var fallbackBad: [String] = []
let maxFail = Int(ProcessInfo.processInfo.environment["X50_MAXFAIL"] ?? "") ?? 30
let only = ProcessInfo.processInfo.environment["X50_ONLY"]
let trace = ProcessInfo.processInfo.environment["X50_TRACE"] != nil

/// The pristine edit buffers captured read-only on 2026-11-27 (before any test touched the synth).
func baseline(_ kind: PatchKind) throws -> Patch {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let name = [PatchKind.program: "cur_prog", .combination: "cur_combi", .multi: "cur_multi"][kind]!
    let bytes = [UInt8](try Data(contentsOf: root.appendingPathComponent("captures/private/2026-11-27-x50-readonly/\(name)-000.syx")))
    return try patchesFromDump(try parseDump(bytes))[0]
}

func run() async throws {
    switch args.first ?? "" {
    case "mode":
        let dev = try X50Device.autoConnect()
        print("before: \(try await dev.modeState().mode)")
        let want = Mode(rawValue: UInt8(args[1])!)!
        let r = try await dev.request(try modeChange(dev.channel, want), expecting: [Fn.loadCompleted, Fn.loadError, Fn.formatError])
        print("reply: \(hexs(r))")
        for ms in [0, 200, 500, 1000, 2000] {
            try await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
            print("after +\(ms)ms: \(try await dev.modeState().mode)")
        }
    case "readmode":
        let dev = try X50Device.autoConnect()
        try await dev.setMode(.combiPlay)
        print("start: \(try await dev.modeState().mode)")
        for kind in [PatchKind.program, .combination, .multi, .global] {
            _ = try await dev.readCurrent(kind)
            print("after reading current \(kind.rawValue): mode \(try await dev.modeState().mode)")
            try await dev.setMode(.combiPlay)
        }
        try await dev.setMode(.combiPlay)
        print("end: \(try await dev.modeState().mode)")
    case "state", "restore":
        let dev = try X50Device.autoConnect()
        let mode = try await dev.modeState().mode
        print("mode \(mode)")
        if args.first == "restore" {
            for kind in [PatchKind.program, .combination, .multi] {
                try await dev.setMode(ParamMap.editMode(for: kind)!)
                try await dev.sendEditBuffer(try baseline(kind))
            }
            try await dev.setMode(.combiPlay)
        }
        for kind in [PatchKind.program, .combination, .multi] {
            let now = try await dev.readCurrent(kind), base = try baseline(kind)
            print("\(kind.rawValue): \"\(now.name)\" \(now.data == base.data ? "identical to baseline" : "DIFFERS from baseline at " + describe(kind, diffOffsets(now.data, base.data)))")
        }
        print("mode now \(try await dev.modeState().mode)")
    case "slots":
        // READ-ONLY: memory-protect flags, then read a sample of stored slots of every kind and compare with the full backup.
        let dev = try X50Device.autoConnect()
        let prot = try await dev.memoryProtect()
        print("memory protect bits: 0b\(String(prot, radix: 2)) (program/combi/multi/drums/arp/ext = bits 0-5)")
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let lib = try Library.fromSyx([UInt8](try Data(contentsOf: repo.appendingPathComponent("captures/private/2026-11-27-FULL-BACKUP/x50-all-data.syx"))))
        var bad = 0, n = 0
        for kind in PatchKind.allCases {
            let picks = kind == .global ? [0] : [0, 1, kind.slotCount / 2, kind.slotCount - 1]
            for i in picks {
                let p = try await dev.readSlot(kind, i)
                guard let ref = lib.get(kind, kind == .global ? nil : i) ?? lib.get(kind, 0) else { print("  no backup for \(kind) \(i)"); continue }
                let diff = (0..<ref.data.count).filter { ref.data[$0] != p.data[$0] }
                n += 1; if !diff.isEmpty { bad += 1 }
                print("  \(kind.rawValue) \(slotLabel(kind, i)) '\(p.name)': " + (diff.isEmpty ? "identical to backup" : "\(diff.count) bytes differ (first at \(diff[0]))"))
            }
        }
        print("\(n - bad)/\(n) identical")
    case "note":
        // Plays one note on the X50's sound engine (performance data only — nothing is stored or changed).
        // usage: x50hw note [note=60] [channel=1] [seconds=1]
        let a = Array(CommandLine.arguments.dropFirst(2)).compactMap { Int($0) }
        let note = a.count > 0 ? a[0] : 60, ch = a.count > 1 ? a[1] : 1, secs = a.count > 2 ? a[2] : 1
        let dev = try X50Device.autoConnect()
        let player = MIDIPlayer(link: dev.link)
        print("note \(note) on channel \(ch) for \(secs)s → \(dev.link.destinationName ?? "?")")
        player.noteOn(note, velocity: 90, channel: ch)
        try await Task.sleep(nanoseconds: UInt64(secs) * 1_000_000_000)
        player.noteOff(note, channel: ch)
        try await Task.sleep(nanoseconds: 200_000_000)
        print("held notes after release: \(player.heldCount)")
    case "ports":
        print("sources:"); for s in MIDILink.sources() { print("  \(s.name)") }
        print("destinations:"); for d in MIDILink.destinations() { print("  \(d.name)") }
    case "verify":
        let all = args.contains("--all")
        let dev = try X50Device.autoConnect()
        print("connected: \(dev.link.destinationName ?? "?")")
        let startMode = try await dev.modeState().mode
        print("front-panel mode at start: \(startMode)")
        var originals: [Patch] = []
        var failed = false
        do {
            for kind in [PatchKind.program, .combination, .multi] {
                originals.append(try await verifyKind(dev, kind, all: all))
            }
            // whole-buffer load: prove sendEditBuffer round-trips, using the program buffer
            print("\n=== whole edit-buffer load")
            try await dev.setMode(.progEdit)
            let po = originals[0]
            let ed = PatchEditor(po, coalesceMs: 0)
            _ = try ed.setName("X50 EDITOR TEST")
            if let f = Spec.shared.table(.program).params.first(where: { $0.name == "TEMPO" }) { _ = try ed.setField(f, natural(f, raw: (getRaw(ed.data, f) + 3) & ((1 << f.bitWidth) - 1))) }
            try await dev.sendEditBuffer(ed.patch)
            let back = try await dev.readCurrent(.program)
            print("sendEditBuffer round trip: \(back.data == ed.data ? "identical" : "DIFFERS at " + describe(.program, diffOffsets(back.data, ed.data)))")
            if back.data != ed.data { failed = true }
            try await dev.sendEditBuffer(po)
            let restored = try await dev.readCurrent(.program)
            print("program buffer restored: \(restored.data == po.data ? "identical" : "DIFFERS")")
            if restored.data != po.data { failed = true }
        } catch {
            print("ERROR: \(error) — restoring")
            failed = true
        }
        // best-effort restore of all three buffers, then the mode
        for o in originals {
            if let m = ParamMap.editMode(for: o.kind) { try? await dev.setMode(m); try? await dev.sendEditBuffer(o) }
        }
        if let m = Mode(rawValue: UInt8(startMode)) { try? await dev.setMode(m) }
        let endMode = try? await dev.modeState().mode
        print("\nfront-panel mode restored: \(endMode.map(String.init) ?? "?") (started \(startMode))")
        if problemCount > 0 { failed = true }
        print(failed ? "RESULT: FAILED (\(problemCount) parameter failures)" : "RESULT: PASS")
        exit(failed ? 1 : 0)
    default:
        print("usage: x50hw ports | verify [--all]")
    }
}

Task { do { try await run() } catch { print("fatal: \(error)"); exit(2) }; exit(0) }
RunLoop.main.run()
