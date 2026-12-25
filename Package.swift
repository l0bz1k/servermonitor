// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ServerMonitor2027",
    platforms: [.macOS(.v11)],
    targets: [
        // Communication, parsing and interpretation. No UI imports.
        .target(name: "LOMKit"),
        .executableTarget(name: "ServerMonitor", dependencies: ["LOMKit"]),
        .testTarget(name: "LOMKitTests", dependencies: ["LOMKit"], resources: [.copy("Fixtures")]),
    ]
)
