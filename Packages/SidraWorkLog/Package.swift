// swift-tools-version: 6.0
import PackageDescription

// The work log client: response models, the HTTP + SSE client and the formatting the web UI uses.
// Foundation only, so `swift test` runs it on the Mac; the views live in the app target.
let package = Package(
    name: "SidraWorkLog",
    platforms: [.iOS("26.0"), .macOS("26.0"), .visionOS("26.0")],
    products: [.library(name: "SidraWorkLog", targets: ["SidraWorkLog"])],
    targets: [
        .target(name: "SidraWorkLog", swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "SidraWorkLogTests", dependencies: ["SidraWorkLog"], resources: [.copy("Fixtures")],
                    swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
