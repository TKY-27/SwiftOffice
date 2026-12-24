// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OfficeFuzz",
    platforms: [.macOS(.v14)],
    dependencies: [.package(name: "SwiftOffice", path: "..")],
    targets: [
        .target(name: "CFuzzer"),
        .executableTarget(
            name: "Fuzz",
            dependencies: ["CFuzzer", .product(name: "SwiftOffice", package: "SwiftOffice")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
