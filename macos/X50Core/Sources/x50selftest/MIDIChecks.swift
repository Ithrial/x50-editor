import Foundation
import X50Core

struct MIDIChecks {
    func messages() throws {
        // plain messages, several in one packet
        try check(ChannelMessage.split([0x90, 60, 100, 0x80, 60, 0]) == [[0x90, 60, 100], [0x80, 60, 0]], "two messages")
        // running status
        try check(ChannelMessage.split([0x90, 60, 100, 64, 90]) == [[0x90, 60, 100], [0x90, 64, 90]], "running status")
        // one-data-byte messages
        try check(ChannelMessage.split([0xc2, 5, 0xd0, 40]) == [[0xc2, 5], [0xd0, 40]], "program change / channel pressure")
        // pitch bend and CC
        try check(ChannelMessage.split([0xe1, 0, 64, 0xb0, 1, 99]) == [[0xe1, 0, 64], [0xb0, 1, 99]], "bend + cc")
        // realtime interleaved, SysEx and system common dropped, a stray data byte ignored
        try check(ChannelMessage.split([0xf8, 0x90, 0xf8, 60, 100]) == [[0x90, 60, 100]], "realtime inside a message")
        try check(ChannelMessage.split([0xf0, 0x42, 0x30, 0xf7, 0x90, 60, 1]) == [[0x90, 60, 1]], "sysex dropped")
        try check(ChannelMessage.split([0xf2, 1, 2, 60, 100]).isEmpty, "system common cancels running status")
        try check(ChannelMessage.split([60, 100]).isEmpty, "data without status")
        try check(ChannelMessage.split([0x90, 60]).isEmpty, "truncated message")
        // remap
        try check(ChannelMessage.remap([0x93, 60, 100], to: 0) == [0x90, 60, 100], "remap to ch1")
        try check(ChannelMessage.remap([0xe3, 1, 2], to: 15) == [0xef, 1, 2], "remap bend to ch16")
        try check(ChannelMessage.remap([0x93, 60, 100], to: nil) == [0x93, 60, 100], "no remap")
        // program / bank filtering
        try check(ChannelMessage.isProgramOrBank([0xc0, 3]) && ChannelMessage.isProgramOrBank([0xb4, 0, 1]) && ChannelMessage.isProgramOrBank([0xb4, 32, 1]), "program+bank")
        try check(!ChannelMessage.isProgramOrBank([0xb0, 1, 64]) && !ChannelMessage.isProgramOrBank([0x90, 60, 100]), "mod wheel and notes pass")
        // note tracking
        try check(ChannelMessage.key([0x92, 60, 100]).map { $0.key == (2 << 8 | 60) && $0.on } == true, "note on key")
        try check(ChannelMessage.key([0x92, 60, 0]).map { !$0.on } == true, "vel 0 is off")
        try check(ChannelMessage.key([0x82, 60, 0]).map { !$0.on } == true, "note off")
        try check(ChannelMessage.key([0xb0, 1, 2]) == nil, "cc is not a note")
        try check(ChannelMessage.noteOnMessage(200, velocity: 0, channel: 17) == [0x91, 127, 1], "clamping")
    }
}

extension MIDIChecks {
    func learn() throws {
        try check(ChannelMessage.controlChange([0xb3, 74, 99]).map { $0.channel == 3 && $0.cc == 74 && $0.value == 99 } == true, "cc parse")
        try check(ChannelMessage.controlChange([0x93, 74, 99]) == nil && ChannelMessage.controlChange([0xb0, 1]) == nil, "non-cc")
        try check(CCScale.value(0, min: 0, max: 99) == 0 && CCScale.value(127, min: 0, max: 99) == 99, "range ends")
        try check(CCScale.value(127, min: -50, max: 50) == 50 && CCScale.value(0, min: -50, max: 50) == -50, "signed range ends")
        try check(CCScale.value(0, min: 0, max: 99, invert: true) == 99 && CCScale.value(127, min: 0, max: 99, invert: true) == 0, "inverted")
        try check(CCScale.value(64, min: 5, max: 5) == 5, "degenerate range")
        for hi in [1, 7, 99, 127, 255, 4095] {                       // monotonic and always in range
            var prev = -1
            for c in 0...127 { let v = CCScale.value(c, min: 0, max: hi); try check(v >= prev && v >= 0 && v <= hi, "monotonic \(hi)"); prev = v }
        }
        for n in [2, 3, 5, 12, 89, 128] {                            // every choice reachable when n <= 128, ends exact
            try check(CCScale.index(0, count: n) == 0 && CCScale.index(127, count: n) == n - 1, "choice ends \(n)")
            try check(Set((0...127).map { CCScale.index($0, count: n) }).count == n, "all \(n) choices reachable")
        }
        try check((0...127).allSatisfy { CCScale.index($0, count: 200) < 200 }, "long lists stay in range")
        try check(CCScale.index(5, count: 1) == 0, "single choice")
    }
}

extension MIDIChecks {
    func devices() throws {
        let anyDev = CCMatch(device: nil, channel: nil, cc: 1)
        let desk = CCMatch(device: "Desk Faders", channel: nil, cc: 1)
        let keys = CCMatch(device: "KeyLab 88", channel: 0, cc: 1)
        try check(desk.matches(device: "Desk Faders", channel: 5, cc: 1), "omni channel matches any channel")
        try check(!desk.matches(device: "KeyLab 88", channel: 5, cc: 1), "other device with the same CC is not matched")
        try check(!desk.matches(device: "Desk Faders", channel: 5, cc: 2), "different CC")
        try check(keys.matches(device: "KeyLab 88", channel: 0, cc: 1) && !keys.matches(device: "KeyLab 88", channel: 1, cc: 1), "channel-specific")
        try check(anyDev.matches(device: "whatever", channel: 9, cc: 1), "any device, any channel")
        try check(!desk.overlaps(keys), "two devices' CC 1 do not collide")
        try check(desk.overlaps(anyDev) && keys.overlaps(anyDev), "any-device overlaps both")
        try check(desk.overlaps(CCMatch(device: "Desk Faders", channel: 3, cc: 1)), "omni overlaps its own channel-specific")
        try check(!keys.overlaps(CCMatch(device: "KeyLab 88", channel: 1, cc: 1)), "different channels on one device do not collide")
    }
}
