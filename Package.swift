// swift-tools-version: 6.0
import Foundation
import PackageDescription

let cltTestingPluginPath = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let testSwiftSettings: [SwiftSetting] = FileManager.default.fileExists(atPath: cltTestingPluginPath)
    ? [.unsafeFlags(["-plugin-path", cltTestingPluginPath])]
    : []

let package = Package(
    name: "GeminiFolders",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .executable(name: "GeminiFolders", targets: ["GeminiFolders"]),
    ],
    targets: [
        .executableTarget(
            name: "GeminiFolders",
            path: "Sources/GeminiFolders",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
            ]
        ),
        .testTarget(
            name: "GeminiFoldersTests",
            dependencies: ["GeminiFolders"],
            path: "Tests/GeminiFoldersTests",
            swiftSettings: testSwiftSettings
        ),
    ]
)
