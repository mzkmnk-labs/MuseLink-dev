// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MuseLink",
    platforms: [.macOS("27.0")],
    products: [.executable(name: "muselink", targets: ["Command"])],
    targets: [
        .target(name: "MuseLink", path: "Sources"),
        .executableTarget(name: "Command", dependencies: ["MuseLink"], path: "CLI"),
        .testTarget(name: "MuseLinkTests", dependencies: ["MuseLink"], path: "Tests"),
    ],
    swiftLanguageModes: [.v6]
)
