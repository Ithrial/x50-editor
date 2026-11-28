// swift-tools-version:5.9
import PackageDescription
let package = Package(
    name: "X50Core",
    platforms: [.macOS(.v13)],
    products: [.library(name: "X50Core", targets: ["X50Core"]), .executable(name: "x50probe", targets: ["x50probe"])],
    targets: [
        .target(name: "X50Core", resources: [.copy("Resources/spec.json"), .copy("Resources/effects.json")]),
        .executableTarget(name: "x50probe", dependencies: ["X50Core"]),
        // Plain executable instead of XCTest/Swift Testing: works with only the Command Line Tools installed.
        // The macOS app (SwiftUI). Build a double-clickable bundle with macos/build-app.sh.
        .executableTarget(name: "X50Editor", dependencies: ["X50Core"]),
        // Hardware check: drives a real X50 over USB (edit buffer only — never sends a WRITE request).
        .executableTarget(name: "x50hw", dependencies: ["X50Core"]),
        .executableTarget(name: "x50selftest", dependencies: ["X50Core"]),
    ]
)
