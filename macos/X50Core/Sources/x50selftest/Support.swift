import Foundation
import X50Core

// Minimal self-contained test harness: no XCTest / Swift Testing, so it builds on a Command-Line-Tools-only Mac.
nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var checks = 0
func check(_ ok: @autoclosure () throws -> Bool, _ msg: @autoclosure () -> String = "", line: Int = #line, file: String = #fileID) {
    checks += 1
    do { if !(try ok()) { failures += 1; print("  FAIL \(file):\(line) \(msg())") } }
    catch { failures += 1; print("  FAIL \(file):\(line) threw \(error) \(msg())") }
}
func expectThrows(line: Int = #line, _ body: () throws -> Void) {
    checks += 1
    do { try body(); failures += 1; print("  FAIL line \(line): expected a throw") } catch {}
}
func run(_ name: String, _ body: () throws -> Void) {
    let before = failures
    print("• \(name)")
    do { try body() } catch { failures += 1; print("  FAIL threw \(error)") }
    print(failures == before ? "  ok" : "  FAILED")
}

enum Repo {
    /// .../korg-x50-editor (tests live in macos/X50Core/Tests/X50CoreTests/)
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let golden: [String: Any] = {
        let d = try! Data(contentsOf: root.appendingPathComponent("test/golden/parity.json"))
        return try! JSONSerialization.jsonObject(with: d) as! [String: Any]
    }()
    static let backupURL = root.appendingPathComponent("captures/private/2026-11-27-FULL-BACKUP/x50-all-data.syx")
    static var hasBackup: Bool { FileManager.default.fileExists(atPath: backupURL.path) }
    static func backupBytes() -> [UInt8] { [UInt8](try! Data(contentsOf: backupURL)) }
    static let backupLibrary: Library = try! Library.fromSyx(backupBytes())
}

func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }
func unhex(_ s: String) -> [UInt8] {
    var out: [UInt8] = []; var i = s.startIndex
    while i < s.endIndex { let j = s.index(i, offsetBy: 2); out.append(UInt8(s[i..<j], radix: 16)!); i = j }
    return out
}

/// FNV-1a over little-endian int32s — same as tools/dev/gen-golden.ts.
struct Fnv {
    var h: UInt32 = 2166136261
    mutating func feed(_ n: Int) {
        var v = UInt32(truncatingIfNeeded: n)
        for _ in 0..<4 { h = (h ^ (v & 0xff)) &* 16777619; v >>= 8 }
    }
    var hex: String { String(format: "%08x", h) }
}
