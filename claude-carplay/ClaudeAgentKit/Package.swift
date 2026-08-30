// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ClaudeAgentKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ClaudeAgentKit", targets: ["ClaudeAgentKit"])
    ],
    targets: [
        .target(name: "ClaudeAgentKit"),
        .testTarget(name: "ClaudeAgentKitTests", dependencies: ["ClaudeAgentKit"])
    ]
)
