#if canImport(CoreMIDI)
import Foundation

public struct DeviceError: Error, CustomStringConvertible, LocalizedError {
    public let message: String
    public init(_ m: String) { message = m }
    public var description: String { message }
    public var errorDescription: String? { message }
}

/// Conversation with one X50: request/reply plumbing over a `MIDILink`.
/// Every method that changes the synth only touches its *edit buffer* — nothing here sends a WRITE request.
public final class X50Device: @unchecked Sendable {
    public let link: MIDILink
    public var channel: Int
    private let lock = NSLock()
    private var inbox: [[UInt8]] = []

    public init(link: MIDILink, channel: Int = 0) {
        self.link = link; self.channel = channel
        link.addHandler { [weak self] m in
            guard let self else { return }
            self.lock.lock(); self.inbox.append(m); self.lock.unlock()
        }
    }

    /// Find "X50"-named ports; throws if the keyboard isn't there.
    public static func autoConnect(match: String = "x50") throws -> X50Device {
        let link = try MIDILink()
        let m = match.lowercased()
        let dests = MIDILink.destinations().filter { $0.name.lowercased().contains(m) }
        let srcs = MIDILink.sources().filter { $0.name.lowercased().contains(m) }
        // Prefer the sound port (SysEx goes there) and the keyboard source (replies come from there).
        guard let d = dests.first(where: { $0.name.lowercased().contains("sound") }) ?? dests.first, !srcs.isEmpty else {
            throw DeviceError("No X50 found. Connect it by USB and make sure it is switched on.")
        }
        link.connect(destination: d, sources: srcs)
        return X50Device(link: link)
    }

    private func drainInbox() { lock.lock(); inbox.removeAll(); lock.unlock() }

    /// Take (and remove) the first inbox message matching `pred`.
    private func take(_ pred: ([UInt8]) -> Bool) -> [UInt8]? {
        lock.lock(); defer { lock.unlock() }
        guard let i = inbox.firstIndex(where: pred) else { return nil }
        return inbox.remove(at: i)
    }

    private func fnOf(_ m: [UInt8]) -> UInt8? { m.count > 5 && m[1] == korgID && m[3] == x50Family ? m[4] : nil }

    /// Send `msg` and wait for the first reply whose function code is in `fns`.
    public func request(_ msg: [UInt8], expecting fns: Set<UInt8>, timeout: Double = 4) async throws -> [UInt8] {
        drainInbox()
        try await link.send(msg)
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if let r = take({ fnOf($0).map(fns.contains) ?? false }) { return r }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        throw DeviceError("The X50 did not answer (waited \(Int(timeout)) s). Check the USB cable and that MIDI is enabled.")
    }

    public func modeState() async throws -> (mode: Int, raw: [UInt8]) {
        let r = try await request(try Req.modeState(channel), expecting: [Fn.modeAndState])
        return (Int(r[5]), r)
    }

    /// Change the front-panel mode. The synth acknowledges before it has finished switching, so this polls the
    /// reported mode until it matches (re-sending once) rather than trusting the ack.
    public func setMode(_ mode: Mode) async throws {
        for attempt in 0..<2 {
            let r = try await request(try modeChange(channel, mode), expecting: [Fn.loadCompleted, Fn.loadError, Fn.formatError])
            if let rep = try parseReply(r), rep != .ack { throw DeviceError("mode change refused: \(rep)") }
            let end = Date().addingTimeInterval(attempt == 0 ? 1.5 : 3)
            while Date() < end {
                try await Task.sleep(nanoseconds: 100_000_000)
                if try await modeState().mode == Int(mode.rawValue) { return }
            }
        }
        throw DeviceError("The X50 did not switch to mode \(mode).")
    }

    /// Read the edit buffer (current program / combination / multi).
    public func readCurrent(_ kind: PatchKind) async throws -> Patch {
        let (req, fn): ([UInt8], UInt8)
        switch kind {
        case .program: (req, fn) = (try Req.currentProgram(channel), Fn.currentProgramDump)
        case .combination: (req, fn) = (try Req.currentCombination(channel), Fn.currentCombinationDump)
        case .multi: (req, fn) = (try Req.currentMulti(channel), Fn.currentMultiDump)
        case .global: (req, fn) = (try Req.global(channel), Fn.globalDump)
        default: throw DeviceError("\(kind) has no edit buffer")
        }
        let r = try await request(req, expecting: [fn, Fn.loadError, Fn.formatError])
        if let rep = try? parseReply(r) { throw DeviceError("the X50 refused the request: \(rep)") }
        guard let p = try patchesFromDump(try parseDump(r)).first else { throw DeviceError("empty dump") }
        return p
    }

    /// Replace the synth's edit buffer with this patch (a whole-buffer dump). Waits for the ack.
    public func sendEditBuffer(_ patch: Patch) async throws {
        var p = patch; p.index = nil
        let r = try await request(try dumpFromPatch(p, channel: channel), expecting: [Fn.loadCompleted, Fn.loadError, Fn.formatError], timeout: 6)
        if let rep = try parseReply(r), rep != .ack { throw DeviceError("the X50 rejected the patch: \(rep)") }
    }

    /// Send PARAMETER CHANGE messages (one per changed parameter) and wait for each acknowledgement.
    public func sendParameterChanges(_ msgs: [[UInt8]]) async throws {
        for m in msgs {
            let r = try await request(m, expecting: [Fn.loadCompleted, Fn.loadError, Fn.formatError])
            if let rep = try parseReply(r), rep != .ack {
                throw DeviceError("parameter change refused (\(rep)): " + m.map { String(format: "%02x", $0) }.joined(separator: " "))
            }
        }
    }

    /// Whole-library backup (ALL DATA DUMP). The synth needs ~40 s to assemble it.
    public func readAll(progress: (@Sendable (Int) -> Void)? = nil) async throws -> [UInt8] {
        drainInbox()
        try await link.send(try Req.all(channel))
        var last = Date(), started = false
        let hardStop = Date().addingTimeInterval(180)
        while Date() < hardStop {
            if let m = take({ self.fnOf($0) == Fn.allDump }) { return m }
            let n = lock.withLock { inbox.count }
            if n > 0 { started = true; last = Date() }
            if !started && Date().timeIntervalSince(last) > 90 { break }
            try await Task.sleep(nanoseconds: 100_000_000)
            progress?(Int(Date().timeIntervalSince(last)))
        }
        throw DeviceError("The X50 did not deliver its full backup in time.")
    }

    // MARK: reading a stored slot / writing to synth memory

    /// Memory-protect bits from the mode-state reply (*20-3): bit 0 program, 1 combination, 2 multi, 3 drums, 4 arp, 5 ext. control.
    public func memoryProtect() async throws -> Int {
        let (_, raw) = try await modeState()
        guard raw.count > 9 else { throw DeviceError("The X50's mode report was too short to read memory protect.") }
        return Int(raw[9])
    }

    public static func protectBit(_ kind: PatchKind) -> Int? {
        switch kind {
        case .program: 0; case .combination: 1; case .multi: 2; case .drumkit: 3; case .arpPattern: 4; case .extControl: 5; case .global: nil
        }
    }

    /// Read one stored object from synth memory (not the edit buffer).
    public func readSlot(_ kind: PatchKind, _ index: Int) async throws -> Patch {
        guard index >= 0, index < kind.slotCount else { throw DeviceError("\(kind.label) \(index) does not exist.") }
        let ch = channel
        let bank = index / bankSize, no = index % bankSize
        let (req, fn): ([UInt8], UInt8)
        switch kind {
        case .program: (req, fn) = (try Req.program(ch, kind: 2, bank: bank, program: no), Fn.programDump)
        case .combination: (req, fn) = (try Req.combination(ch, kind: 2, bank: bank, no: no), Fn.combinationDump)
        case .multi: (req, fn) = (try Req.multi(ch, one: true, no: index), Fn.multiDump)
        case .drumkit: (req, fn) = (try Req.drumkit(ch, one: true, no: index), Fn.drumkitDump)
        case .arpPattern: (req, fn) = (try Req.arpPattern(ch, one: true, no: index), Fn.arpPatternDump)
        case .extControl: (req, fn) = (try Req.extControl(ch, one: true, no: index), Fn.extControlDump)
        case .global: (req, fn) = (try Req.global(ch), Fn.globalDump)
        }
        let r = try await request(req, expecting: [fn, Fn.loadError, Fn.formatError], timeout: 6)
        if let rep = try? parseReply(r) { throw DeviceError("the X50 refused the request: \(rep)") }
        guard var p = try patchesFromDump(try parseDump(r)).first else { throw DeviceError("empty dump") }
        p.index = kind == .global ? nil : index
        return p
    }

    public struct WriteReport {
        public let kind: PatchKind
        public let index: Int
        /// byte offsets that differ between what was sent and what the synth now holds (empty = verified identical)
        public let mismatches: [Int]
        public var verified: Bool { mismatches.isEmpty }
    }

    /// Store `patch` into synth memory slot `index`, then read the slot back and compare every byte.
    /// Programs, combinations and multis go through the edit buffer + WRITE REQUEST (what the Write key does);
    /// the other kinds are loaded as a data dump. Nothing is written when the kind's memory protect is on.
    public func write(_ patch: Patch, to index: Int) async throws -> WriteReport {
        let kind = patch.kind
        guard index >= 0, index < kind.slotCount else { throw DeviceError("\(kind.label) \(index) does not exist on the X50.") }
        guard patch.data.count == kind.tableSize else { throw DeviceError("This \(kind.label.lowercased()) has the wrong size.") }
        if let bit = Self.protectBit(kind), try await memoryProtect() >> bit & 1 == 1 {
            throw DeviceError("The X50's memory is protected for \(kind.label.lowercased())s. Turn memory protect off in Global mode, then write again.")
        }
        var out = patch; out.index = nil
        func check(_ r: [UInt8]) throws {
            if let rep = try parseReply(r) {
                switch rep {
                case .ack, .writeOk: break
                default: throw DeviceError("the X50 refused the write: \(rep)")
                }
            }
        }
        if let mode = ParamMap.editMode(for: kind) {
            try await setMode(mode)
            try await sendEditBuffer(out)
            let ch = channel
            let w: [UInt8]
            switch kind {
            case .program: w = try WriteReq.program(ch, bank: index / bankSize, no: index % bankSize)
            case .combination: w = try WriteReq.combination(ch, bank: index / bankSize, no: index % bankSize)
            default: w = try WriteReq.multi(ch, no: index)
            }
            try check(try await request(w, expecting: [Fn.writeCompleted, Fn.writeError, Fn.formatError], timeout: 8))
        } else {
            var target = out; target.index = kind == .global ? nil : index
            let msg = try dumpFromPatch(target, channel: channel)
            var r = try await request(msg, expecting: [Fn.loadCompleted, Fn.loadError, Fn.formatError], timeout: 8)
            if case .loadError(2, _)? = try parseReply(r) {          // "wrong mode": these load from Global mode
                try await setMode(.global)
                r = try await request(msg, expecting: [Fn.loadCompleted, Fn.loadError, Fn.formatError], timeout: 8)
            }
            try check(r)
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        let back = try await readSlot(kind, index)
        let mism = (0..<patch.data.count).filter { patch.data[$0] != back.data[$0] }
        return WriteReport(kind: kind, index: index, mismatches: mism)
    }
}
#endif
