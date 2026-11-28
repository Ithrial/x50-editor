// Read-only: list CoreMIDI sources/destinations/devices. Sends nothing.
import CoreMIDI
import Foundation

func name(_ obj: MIDIObjectRef) -> String {
    var s: Unmanaged<CFString>?
    MIDIObjectGetStringProperty(obj, kMIDIPropertyDisplayName, &s)
    return (s?.takeRetainedValue() as String?) ?? "?"
}
print("sources: \(MIDIGetNumberOfSources())  destinations: \(MIDIGetNumberOfDestinations())  devices: \(MIDIGetNumberOfDevices())  externalDevices: \(MIDIGetNumberOfExternalDevices())")
for i in 0..<MIDIGetNumberOfSources() { print("  SRC[\(i)] \(name(MIDIGetSource(i)))") }
for i in 0..<MIDIGetNumberOfDestinations() { print("  DST[\(i)] \(name(MIDIGetDestination(i)))") }
for i in 0..<MIDIGetNumberOfDevices() { print("  DEV[\(i)] \(name(MIDIGetDevice(i)))") }
