// swift-tools-version: 5.10
import PackageDescription

// UI-free logic shared by every Olympia client (iPhone, iPad, later Mac):
// the RTVI wire format of the Merlin Voice data channel, the dialogue state
// machine that drives the orb, and the orb's fixed geometry. Everything here
// is covered by `swift test` on the Mac, no simulator needed.
let package = Package(
    name: "OlympiaCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "OlympiaCore", targets: ["OlympiaCore"]),
    ],
    targets: [
        .target(name: "OlympiaCore"),
        .testTarget(name: "OlympiaCoreTests", dependencies: ["OlympiaCore"]),
    ]
)
