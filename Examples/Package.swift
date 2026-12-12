// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OfficeExamples",
    platforms: [.macOS(.v14)],
    dependencies: [.package(name: "SwiftOffice", path: "..")],
    targets: [
        .executableTarget(
            name: "Convert",
            dependencies: [.product(name: "SwiftOffice", package: "SwiftOffice")],
            path: ".",
            exclude: ["SlidePreview.swift"],
            sources: ["Convert.swift"]
        )
    ]
)
