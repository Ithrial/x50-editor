import Foundation

/// Pure helpers for ordinary (non-SysEx) MIDI messages — splitting a raw packet and moving it to another channel.
public enum ChannelMessage {
    /// Splits the bytes of one CoreMIDI packet into whole channel-voice messages, honouring running status.
    /// SysEx, system-common and realtime bytes (clock, active sensing…) are dropped.
    public static func split(_ bytes: [UInt8]) -> [[UInt8]] {
        var out: [[UInt8]] = []
        var status: UInt8?
        var data: [UInt8] = []
        var inSysex = false
        func need(_ s: UInt8) -> Int { (s & 0xf0) == 0xc0 || (s & 0xf0) == 0xd0 ? 1 : 2 }
        for b in bytes {
            if b >= 0xf8 { continue }                       // realtime may appear anywhere
            if b & 0x80 != 0 {
                if b == 0xf0 { inSysex = true; status = nil; data = []; continue }
                if b == 0xf7 { inSysex = false; status = nil; data = []; continue }
                inSysex = false
                if b >= 0xf0 { status = nil; data = []; continue }   // system common: ignored
                status = b; data = []
                continue
            }
            if inSysex { continue }
            guard let s = status else { continue }
            data.append(b)
            if data.count == need(s) { out.append([s] + data); data = [] }   // status stays: running status
        }
        return out
    }

    /// The same message on `channel` (0-based), or unchanged when `channel` is nil.
    public static func remap(_ m: [UInt8], to channel: Int?) -> [UInt8] {
        guard let channel, let s = m.first, s >= 0x80, s < 0xf0 else { return m }
        var o = m; o[0] = (s & 0xf0) | UInt8(channel & 0x0f); return o
    }

    /// Program change, and Bank Select (CC 0 / 32): these would swap the program under the editor.
    public static func isProgramOrBank(_ m: [UInt8]) -> Bool {
        guard let s = m.first else { return false }
        if s & 0xf0 == 0xc0 { return true }
        return s & 0xf0 == 0xb0 && m.count > 1 && (m[1] == 0 || m[1] == 32)
    }

    public static func noteOnMessage(_ note: Int, velocity: Int, channel: Int) -> [UInt8] {
        [0x90 | UInt8(channel & 0x0f), UInt8(min(max(note, 0), 127)), UInt8(min(max(velocity, 1), 127))]
    }
    public static func noteOffMessage(_ note: Int, channel: Int) -> [UInt8] {
        [0x80 | UInt8(channel & 0x0f), UInt8(min(max(note, 0), 127)), 0]
    }
    /// Identifies a sounding note: channel << 8 | note.
    public static func key(_ m: [UInt8]) -> (key: Int, on: Bool)? {
        guard m.count == 3, m[0] & 0xf0 == 0x90 || m[0] & 0xf0 == 0x80 else { return nil }
        let on = m[0] & 0xf0 == 0x90 && m[2] > 0
        return (Int(m[0] & 0x0f) << 8 | Int(m[1]), on)
    }

    /// (channel 0-15, controller, value) for a Control Change message.
    public static func controlChange(_ m: [UInt8]) -> (channel: Int, cc: Int, value: Int)? {
        guard m.count == 3, m[0] & 0xf0 == 0xb0 else { return nil }
        return (Int(m[0] & 0x0f), Int(m[1]), Int(m[2]))
    }
}

/// Maps a controller value (0…127) onto a parameter range or a list of choices.
public enum CCScale {
    public static func value(_ cc: Int, min lo: Int, max hi: Int, invert: Bool = false) -> Int {
        let c = Swift.min(Swift.max(cc, 0), 127)
        let v = invert ? 127 - c : c
        guard hi > lo else { return lo }
        return lo + Int((Double(v) / 127.0 * Double(hi - lo)).rounded())
    }
    /// Picks one of `count` equal slices of the controller's travel.
    public static func index(_ cc: Int, count: Int, invert: Bool = false) -> Int {
        guard count > 1 else { return 0 }
        let c = Swift.min(Swift.max(cc, 0), 127)
        let v = invert ? 127 - c : c
        return Swift.min(count - 1, v * count / 128)
    }
}
