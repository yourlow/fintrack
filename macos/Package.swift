// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FinTrack",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "FinTrack",
            path: "Sources/FinTrack",
            linkerSettings: [.linkedLibrary("sqlite3")]
        )
    ],
    swiftLanguageModes: [.v5]
)
