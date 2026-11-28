// syxtool — minimal CoreMIDI SysEx send/receive probe for the X50 editor project.
// Usage: syxtool <dest-substring> <src-substring> <timeout-sec> <outprefix> <hexmsg> [hexmsg...]
// Sends each hex message (spaces allowed) to the matching destination, collects every SysEx received on matching
// sources until <timeout-sec> of silence, writes each to <outprefix>-NNN.syx and prints hex. READ-ONLY by itself:
// what is sent is whatever you pass in.
import CoreMIDI
import Foundation

func dispName(_ o: MIDIObjectRef) -> String {
    var s: Unmanaged<CFString>?
    MIDIObjectGetStringProperty(o, kMIDIPropertyDisplayName, &s)
    return (s?.takeRetainedValue() as String?) ?? ""
}
let a = CommandLine.arguments
guard a.count >= 6 else { FileHandle.standardError.write("usage: syxtool dest src timeout outprefix hex...\n".data(using: .utf8)!); exit(2) }
let destSub = a[1].lowercased(), srcSub = a[2].lowercased(), quiet = Double(a[3]) ?? 2.0, prefix = a[4]
let msgs: [[UInt8]] = a[5...].map { s in
    s.split(separator: " ").compactMap { UInt8($0, radix: 16) }
}

var client = MIDIClientRef()
MIDIClientCreate("syxtool" as CFString, nil, nil, &client)

var buf = [UInt8](), inSysex = false
var captured: [[UInt8]] = []
var lastRx = Date()
let lock = NSLock()
var port = MIDIPortRef()
MIDIInputPortCreateWithBlock(client, "in" as CFString, &port) { list, _ in
    lock.lock(); defer { lock.unlock() }
    var p = list.pointee.packet
    for _ in 0..<list.pointee.numPackets {
        let n = Int(p.length)
        withUnsafeBytes(of: p.data) { raw in
            for i in 0..<n {
                let b = raw[i]
                if b >= 0xF8 { continue }               // realtime bytes may interleave; ignore
                if b == 0xF0 { buf = [b]; inSysex = true }
                else if inSysex { buf.append(b); if b == 0xF7 { captured.append(buf); inSysex = false; lastRx = Date() } }
            }
        }
        p = MIDIPacketNext(&p).pointee
    }
}
var nsrc = 0
for i in 0..<MIDIGetNumberOfSources() {
    let s = MIDIGetSource(i)
    if dispName(s).lowercased().contains(srcSub) { MIDIPortConnectSource(port, s, nil); nsrc += 1; print("listening: \(dispName(s))") }
}
var dest: MIDIEndpointRef = 0
for i in 0..<MIDIGetNumberOfDestinations() {
    let d = MIDIGetDestination(i)
    if dispName(d).lowercased().contains(destSub) { dest = d; print("sending to: \(dispName(d))"); break }
}
guard nsrc > 0, dest != 0 else { print("ERROR: endpoints not found (src=\(nsrc) dest=\(dest))"); exit(3) }

var out = MIDIPortRef()
MIDIOutputPortCreate(client, "out" as CFString, &out)
func send(_ bytes: [UInt8]) {
    bytes.withUnsafeBufferPointer { bp in
        var req = MIDISysexSendRequest(destination: dest, data: bp.baseAddress!, bytesToSend: UInt32(bytes.count),
                                       complete: false, reserved: (0, 0, 0),
                                       completionProc: { r in r.pointee.complete = true }, completionRefCon: nil)
        MIDISendSysex(&req)
        while !req.complete.boolValue { usleep(1000) }
    }
}
for m in msgs {
    print("TX \(m.map { String(format: "%02x", $0) }.joined(separator: " "))")
    send(m)
    usleep(150_000)
}
lastRx = Date()
let maxSec = Double(ProcessInfo.processInfo.environment["SYX_MAXSEC"] ?? "30") ?? 30
let hardStop = Date().addingTimeInterval(maxSec)
while Date().timeIntervalSince(lastRx) < quiet && Date() < hardStop { usleep(20_000) }
lock.lock()
for (i, m) in captured.enumerated() {
    let path = String(format: "%@-%03d.syx", prefix, i)
    try? Data(m).write(to: URL(fileURLWithPath: path))
    let hex = m.count > 48 ? m.prefix(24).map { String(format: "%02x", $0) }.joined(separator: " ") + " … " + m.suffix(8).map { String(format: "%02x", $0) }.joined(separator: " ") : m.map { String(format: "%02x", $0) }.joined(separator: " ")
    print("RX[\(i)] \(m.count) bytes -> \(path)\n     \(hex)")
}
print("received \(captured.count) sysex message(s)")
lock.unlock()
