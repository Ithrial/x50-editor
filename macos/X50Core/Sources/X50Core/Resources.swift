import Foundation

/// Locates spec.json / effects.json: inside a packaged .app they live in Contents/Resources; during development
/// (swift run / tests) they come from the SwiftPM resource bundle.
enum X50Resources {
    static func data(_ name: String) -> Data {
        if let u = Bundle.main.url(forResource: name, withExtension: "json"), let d = try? Data(contentsOf: u) { return d }
        guard let u = Bundle.module.url(forResource: name, withExtension: "json"), let d = try? Data(contentsOf: u) else {
            fatalError("\(name).json is missing — the app bundle is incomplete")
        }
        return d
    }
}
