// swift-tools-version:5.9
// Daylit for macOS. `swift test` runs the core tests; mac/build.sh builds and assembles Daylit.app.
import PackageDescription

let package = Package(
    name: "Daylit",
    platforms: [.macOS(.v14)],
    targets: [
        // Decisions with no AppKit: config, sun, brightness target, hand-set hold, light/dark, HA template.
        .target(name: "DaylitCore"),
        // The menu-bar app: displays, keys, Home Assistant calls, UI.
        // TV mode's virtual screen: Objective-C, because the CoreGraphics classes it uses are undocumented.
        // SwiftPM builds Objective-C without ARC by default; the screen must go away when its object is released.
        .target(name: "VirtualDisplay", cSettings: [.unsafeFlags(["-fobjc-arc"])]),
        .executableTarget(name: "Daylit", dependencies: ["DaylitCore", "VirtualDisplay"]),
        .testTarget(name: "DaylitCoreTests", dependencies: ["DaylitCore"]),
    ]
)
