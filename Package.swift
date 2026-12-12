// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "SwiftPPTX",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
        .tvOS(.v17),
        .watchOS(.v10),
        .visionOS(.v1)
    ],
    products: [
        .library(
            name: "SwiftPPTX",
            targets: ["SwiftPPTX"]
        )
    ],
    targets: [
        .systemLibrary(
            name: "CZLib",
            pkgConfig: "zlib",
            providers: [
                .apt(["zlib1g-dev"])
            ]
        ),
        .target(
            name: "SwiftPPTX",
            dependencies: [
                .target(name: "CZLib", condition: .when(platforms: [.linux]))
            ]
        ),
        .testTarget(
            name: "SwiftPPTXTests",
            dependencies: ["SwiftPPTX"],
            resources: [
                .copy("Fixtures")
            ]
        )
    ]
)
