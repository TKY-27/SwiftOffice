// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OfficeExamples",
    platforms: [.macOS(.v14)],
    dependencies: [.package(name: "SwiftOffice", path: "..")],
    targets: [
        .executableTarget(
            name: "QuickStart",
            dependencies: [.product(name: "SwiftOffice", package: "SwiftOffice")]
        ),
        .executableTarget(
            name: "Gallery",
            dependencies: [.product(name: "SwiftOffice", package: "SwiftOffice")]
        ),
        .executableTarget(
            name: "Convert",
            dependencies: [.product(name: "SwiftOffice", package: "SwiftOffice")]
        ),
        .executableTarget(
            name: "SlidePreview",
            dependencies: [
                .product(name: "SwiftPPTX", package: "SwiftOffice"),
                .product(name: "SwiftOfficeRender", package: "SwiftOffice")
            ]
        )
    ]
)
