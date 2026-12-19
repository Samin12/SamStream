// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SamStreamCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    targets: [
        .target(name: "SamStreamCore", path: ".",
                exclude: ["Sources/App", "Sources/Views", "Tests",
                          "Tools", "ThirdParty", "README.md", "UPSTREAM.md", "Screenshots", "IntegrationTests",
                          "Assets", "Brand", "SamStream.xcodeproj", "project.yml", "Config"],
                sources: ["Sources/Domain", "Sources/Accounts", "Sources/Network", "Sources/Demo", "Sources/Player"],
                resources: [.process("DemoResources")]),
        .testTarget(name: "SamStreamCoreTests", dependencies: ["SamStreamCore"], path: "Tests")
    ],
    swiftLanguageModes: [.v5]
)
