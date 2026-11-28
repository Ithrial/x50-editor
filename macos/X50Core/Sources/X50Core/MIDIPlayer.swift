#if canImport(CoreMIDI)
import Foundation

/// Plays notes on the X50: forwards a chosen controller to it, and drives the on-screen keyboard.
/// Remembers every sounding note so Panic (and switching input) can always release them.
/// A controller a mapping listens to. `device` / `channel` nil = any.
public struct CCMatch: Hashable {
    public var device: String?
    public var channel: Int?
    public var cc: Int
    public init(device: String?, channel: Int?, cc: Int) { self.device = device; self.channel = channel; self.cc = cc }
    public func matches(device d: String, channel c: Int, cc n: Int) -> Bool {
        cc == n && (device == nil || device == d) && (channel == nil || channel == c)
    }
    /// Would two mappings react to the same message?
    public func overlaps(_ o: CCMatch) -> Bool {
        cc == o.cc && (device == nil || o.device == nil || device == o.device) && (channel == nil || o.channel == nil || channel == o.channel)
    }
}

public final class MIDIPlayer: @unchecked Sendable {
    public let link: MIDILink
    private let lock = NSLock()
    private var held = Set<Int>()
    private var forceChannel: Int?          // 0-based; nil = keep the controller's own channel
    private var lastActivity = Date.distantPast
    private var learning = false
    private var mapped: [CCMatch] = []
    private var ccHandler: (@Sendable (_ device: String, _ channel: Int, _ cc: Int, _ value: Int, _ learned: Bool) -> Void)?

    public init(link: MIDILink) {
        self.link = link
        link.setThruHandler { [weak self] bytes, device in self?.fromController(bytes, device: device) }
    }
    deinit { link.setThruHandler(nil); link.connectThru(sources: []) }

    /// 1…16 forces every forwarded message onto that channel; nil keeps the channel as played.
    public func setChannel(_ ch: Int?) { lock.withLock { forceChannel = ch.map { min(max($0, 1), 16) - 1 } } }

    /// Listen to any number of controllers at once.
    public func setInputs(_ e: [MIDILink.Endpoint]) {
        link.connectThru(sources: e)
        releaseHeld()
    }

    public var recentActivity: Bool { lock.withLock { Date().timeIntervalSince(lastActivity) < 0.25 } }
    public var heldCount: Int { lock.withLock { held.count } }

    /// MIDI learn. While `learning`, the next controller message goes to the handler (learned = true) instead of the X50.
    /// Controllers whose key is in `mapped` are consumed by the handler (learned = false) and are not forwarded.
    public func setLearning(_ on: Bool) { lock.withLock { learning = on } }
    public func setMapped(_ m: [CCMatch]) { lock.withLock { mapped = m } }
    public func setControlHandler(_ h: (@Sendable (_ device: String, _ channel: Int, _ cc: Int, _ value: Int, _ learned: Bool) -> Void)?) {
        lock.withLock { ccHandler = h }
    }

    private func fromController(_ raw: [UInt8], device: String) {
        for m in ChannelMessage.split(raw) {
            if ChannelMessage.isProgramOrBank(m) { continue }       // would swap the program under the editor
            if let c = ChannelMessage.controlChange(m) {
                let (isLearning, isMapped, h) = lock.withLock { (learning, mapped.contains { $0.matches(device: device, channel: c.channel, cc: c.cc) }, ccHandler) }
                if isLearning || isMapped {
                    h?(device, c.channel, c.cc, c.value, isLearning)
                    lock.withLock { lastActivity = Date() }
                    continue
                }
            }
            let ch = lock.withLock { forceChannel }
            let out = ChannelMessage.remap(m, to: ch)
            if let k = ChannelMessage.key(out) { lock.withLock { if k.on { held.insert(k.key) } else { held.remove(k.key) } } }
            link.sendShort(out)
            lock.withLock { lastActivity = Date() }
        }
    }

    // MARK: on-screen keyboard

    /// `channel` is 1…16.
    public func noteOn(_ note: Int, velocity: Int, channel: Int) {
        let m = ChannelMessage.noteOnMessage(note, velocity: velocity, channel: channel - 1)
        if let k = ChannelMessage.key(m) { lock.withLock { held.insert(k.key); lastActivity = Date() } }
        link.sendShort(m)
    }
    public func noteOff(_ note: Int, channel: Int) {
        let m = ChannelMessage.noteOffMessage(note, channel: channel - 1)
        if let k = ChannelMessage.key(m) { lock.withLock { _ = held.remove(k.key) } }
        link.sendShort(m)
    }

    /// Note-off for everything we know is sounding.
    public func releaseHeld() {
        let keys = lock.withLock { () -> [Int] in let k = Array(held); held.removeAll(); return k }
        for k in keys { link.sendShort(ChannelMessage.noteOffMessage(k & 0x7f, channel: k >> 8)) }
    }

    /// Panic: release known notes, then sustain-off, All Sound Off and All Notes Off on every channel.
    public func panic() {
        releaseHeld()
        for ch in 0..<16 {
            for cc: UInt8 in [64, 123, 120] { link.sendShort([0xb0 | UInt8(ch), cc, 0]) }
        }
    }
}
#endif
