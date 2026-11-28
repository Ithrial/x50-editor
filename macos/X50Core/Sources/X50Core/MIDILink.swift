#if canImport(CoreMIDI)
import CoreMIDI
import Foundation

/// Thin CoreMIDI wrapper: finds endpoints, sends SysEx, and assembles incoming SysEx into whole messages.
/// Knows nothing about the X50 — see `X50Device` for that.
public final class MIDILink: @unchecked Sendable {
    public struct Endpoint: Hashable, Sendable {
        public let ref: MIDIEndpointRef
        public let name: String
    }

    public static func name(of o: MIDIObjectRef) -> String {
        var s: Unmanaged<CFString>?
        MIDIObjectGetStringProperty(o, kMIDIPropertyDisplayName, &s)
        return (s?.takeRetainedValue() as String?) ?? ""
    }
    public static func sources() -> [Endpoint] { (0..<MIDIGetNumberOfSources()).map { let s = MIDIGetSource($0); return Endpoint(ref: s, name: name(of: s)) } }
    public static func destinations() -> [Endpoint] { (0..<MIDIGetNumberOfDestinations()).map { let d = MIDIGetDestination($0); return Endpoint(ref: d, name: name(of: d)) } }

    private var client = MIDIClientRef()
    private var inPort = MIDIPortRef()
    private var outPort = MIDIPortRef()
    private var thruPort = MIDIPortRef()
    private var thruSources: [Endpoint] = []
    private var thruHandler: (([UInt8], String) -> Void)?
    private let lock = NSLock()
    private var buffer: [UInt8] = []
    private var inSysex = false
    private var destination: Endpoint?
    private var connectedSources: [Endpoint] = []
    private var handlers: [Int: ([UInt8]) -> Void] = [:]
    private var nextHandler = 0
    /// Called (any thread) when CoreMIDI's endpoint list changes (keyboard plugged / unplugged).
    public var onSetupChanged: (() -> Void)?

    public init() throws {
        var st = MIDIClientCreateWithBlock("X50 Editor" as CFString, &client) { [weak self] note in
            if note.pointee.messageID == .msgSetupChanged { self?.onSetupChanged?() }
        }
        guard st == noErr else { throw SysexError("CoreMIDI client failed (\(st))") }
        st = MIDIInputPortCreateWithBlock(client, "X50 In" as CFString, &inPort) { [weak self] list, _ in self?.receive(list) }
        guard st == noErr else { throw SysexError("CoreMIDI input port failed (\(st))") }
        st = MIDIOutputPortCreate(client, "X50 Out" as CFString, &outPort)
        guard st == noErr else { throw SysexError("CoreMIDI output port failed (\(st))") }
        st = MIDIInputPortCreateWithBlock(client, "Controller In" as CFString, &thruPort) { [weak self] list, refCon in self?.receiveThru(list, refCon) }
        guard st == noErr else { throw SysexError("CoreMIDI controller port failed (\(st))") }
    }

    deinit {
        MIDIPortDispose(inPort); MIDIPortDispose(outPort); MIDIPortDispose(thruPort); MIDIClientDispose(client)
    }

    public func connect(destination d: Endpoint, sources s: [Endpoint]) {
        lock.lock(); defer { lock.unlock() }
        for old in connectedSources { MIDIPortDisconnectSource(inPort, old.ref) }
        destination = d
        connectedSources = s
        for src in s { MIDIPortConnectSource(inPort, src.ref, nil) }
        buffer = []; inSysex = false
    }
    public var isConnected: Bool { lock.lock(); defer { lock.unlock() }; return destination != nil }
    public var destinationName: String? { lock.lock(); defer { lock.unlock() }; return destination?.name }

    /// Every complete SysEx message is delivered here (CoreMIDI thread). Returns a token for removal.
    @discardableResult
    public func addHandler(_ fn: @escaping ([UInt8]) -> Void) -> Int {
        lock.lock(); defer { lock.unlock() }
        let id = nextHandler; nextHandler += 1; handlers[id] = fn; return id
    }
    public func removeHandler(_ id: Int) { lock.lock(); handlers[id] = nil; lock.unlock() }

    private func receive(_ list: UnsafePointer<MIDIPacketList>) {
        var done: [[UInt8]] = []
        lock.lock()
        var p = list.pointee.packet
        for _ in 0..<list.pointee.numPackets {
            let n = Int(p.length)
            withUnsafeBytes(of: p.data) { raw in
                for i in 0..<n {
                    let b = raw[i]
                    if b >= 0xf8 { continue }                       // realtime bytes may interleave inside SysEx
                    if b == 0xf0 { buffer = [b]; inSysex = true }
                    else if inSysex {
                        if b & 0x80 != 0 && b != 0xf7 { inSysex = false; buffer = []; continue }   // status byte aborts SysEx
                        buffer.append(b)
                        if b == 0xf7 { done.append(buffer); buffer = []; inSysex = false }
                    }
                }
            }
            p = MIDIPacketNext(&p).pointee
        }
        let hs = Array(handlers.values)
        lock.unlock()
        for m in done { for h in hs { h(m) } }
    }

    // MARK: notes / controllers (performance data — never touches the synth's memory)

    /// Sends one ordinary MIDI message (note, controller, bend…) to the X50, without waiting.
    public func sendShort(_ bytes: [UInt8]) {
        guard let dest = lock.withLock({ destination }), !bytes.isEmpty, bytes.count <= 3 else { return }
        let size = 64
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 4)
        defer { raw.deallocate() }
        let list = raw.assumingMemoryBound(to: MIDIPacketList.self)
        let p = MIDIPacketListInit(list)
        _ = MIDIPacketListAdd(list, size, p, 0, bytes.count, bytes)
        MIDISend(outPort, dest.ref, list)
    }

    /// Choose which sources feed `setThruHandler` (the player's controller input). Empty = none.
    public func connectThru(sources s: [Endpoint]) {
        lock.lock(); defer { lock.unlock() }
        for old in thruSources { MIDIPortDisconnectSource(thruPort, old.ref) }
        thruSources = s
        for (i, src) in s.enumerated() { MIDIPortConnectSource(thruPort, src.ref, UnsafeMutableRawPointer(bitPattern: i + 1)) }
    }
    /// The handler receives the raw bytes of each packet and the name of the input device they came from.
    public func setThruHandler(_ fn: (([UInt8], String) -> Void)?) { lock.withLock { thruHandler = fn } }

    private func receiveThru(_ list: UnsafePointer<MIDIPacketList>, _ refCon: UnsafeMutableRawPointer?) {
        let idx = Int(bitPattern: refCon) - 1
        let (h, device) = lock.withLock { (thruHandler, thruSources.indices.contains(idx) ? thruSources[idx].name : "") }
        guard let h else { return }
        var p = list.pointee.packet
        for _ in 0..<list.pointee.numPackets {
            let n = Int(p.length)
            let bytes = withUnsafeBytes(of: p.data) { Array($0.prefix(n)) }
            h(bytes, device)
            p = MIDIPacketNext(&p).pointee
        }
    }

    /// Sends one SysEx message and returns when CoreMIDI has handed every byte to the driver.
    public func send(_ bytes: [UInt8]) async throws {
        let dest = lock.withLock { destination }
        guard let dest else { throw SysexError("MIDI not connected") }
        let data = UnsafeMutablePointer<UInt8>.allocate(capacity: bytes.count)
        data.initialize(from: bytes, count: bytes.count)
        let req = UnsafeMutablePointer<MIDISysexSendRequest>.allocate(capacity: 1)
        req.initialize(to: MIDISysexSendRequest(destination: dest.ref, data: data, bytesToSend: UInt32(bytes.count),
                                                complete: false, reserved: (0, 0, 0),
                                                completionProc: { $0.pointee.complete = true }, completionRefCon: nil))
        defer { req.deallocate(); data.deallocate() }
        let st = MIDISendSysex(req)
        guard st == noErr else { throw SysexError("MIDISendSysex failed (\(st))") }
        while !req.pointee.complete.boolValue { try await Task.sleep(nanoseconds: 1_000_000) }
    }
}
#endif
