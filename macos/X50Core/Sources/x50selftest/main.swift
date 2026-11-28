import Foundation
import X50Core

// Parity + real-data self-test. Run:  swift run x50selftest   (exit code 1 on any failure)
setvbuf(stdout, nil, _IONBF, 0)
let fc = FormatChecks()
let sx = SysexParity(), sp = SpecParity(), bp = BackupParity(), ep = EditorParity()
run("sysex: message vectors", sx.messageVectors)
run("sysex: 7→8 packing", sx.packing)
run("sysex: 14-bit value codec", sx.valueCodec)
run("sysex: replies", sx.replies)
run("sysex: bad frames rejected", sx.rejectsBadFrames)
run("midi: message splitting / remap / filters", MIDIChecks().messages)
run("midi: learn scaling", MIDIChecks().learn)
run("midi: multi-device matching", MIDIChecks().devices)
run("spec: table shape", sp.tableShape)
run("spec: effect shape", sp.effectShape)
run("format: labels + samples", fc.expectedLabels)
run("format: samples", fc.samples)
if Repo.hasBackup {
    run("backup: layout + byte-identical rebuild", bp.layoutAndRoundTrip)
    run("backup: field/effect/name digests (781,591 values)", bp.fieldDigests)
    run("backup: slot labels + export/import", bp.labelsAndExport)
    run("export: all-data rebuild is byte-identical", ExportChecks().allDataRebuild)
    run("format: real values fit their controls", fc.realValuesFitControls)
    run("editor: seeded 600-op script", ep.seededScript)
} else {
    print("• real-backup tests SKIPPED (captures/private/… not present)")
}
print("\n\(checks) checks, \(failures) failures")
exit(failures == 0 ? 0 : 1)
