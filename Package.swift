// swift-tools-version: 6.0
import PackageDescription

let modules = ["SwiftOffice", "SwiftOfficeCore", "SwiftOfficeRender", "SwiftDOCX", "SwiftXLSX", "SwiftPPTX"]
let documentDependencies: [Target.Dependency] = ["SwiftOfficeCore", "SwiftOfficeRender"]

let package = Package(
    name: "SwiftOffice",
    platforms: [.macOS(.v14), .iOS(.v17), .tvOS(.v17), .watchOS(.v10), .visionOS(.v1)],
    products: modules.map { .library(name: $0, targets: [$0]) } + [
        .library(name: "SwiftOfficeC", type: .dynamic, targets: ["SwiftOfficeC"]),
        .executable(name: "swiftoffice", targets: ["SwiftOfficeCLI"])
    ],
    targets: [
        .systemLibrary(name: "CZLib", pkgConfig: "zlib", providers: [.apt(["zlib1g-dev"])]),
        .target(name: "SwiftOfficeCore", dependencies: [
            .target(name: "CZLib", condition: .when(platforms: [.linux]))
        ]),
        .target(name: "SwiftOfficeRender", dependencies: ["SwiftOfficeCore"]),
        .target(name: "SwiftPPTX", dependencies: documentDependencies),
        .target(name: "SwiftDOCX", dependencies: documentDependencies),
        .target(name: "SwiftXLSX", dependencies: documentDependencies),
        .target(name: "SwiftOffice", dependencies: [
            "SwiftOfficeCore", "SwiftOfficeRender", "SwiftPPTX", "SwiftDOCX", "SwiftXLSX"
        ]),
        .target(name: "SwiftOfficeC", dependencies: [
            "SwiftOffice", "SwiftOfficeCore", "SwiftOfficeRender", "SwiftPPTX", "SwiftDOCX", "SwiftXLSX"
        ]),
        .target(name: "SwiftOfficeCLIKit", dependencies: ["SwiftOffice", "SwiftOfficeCore"]),
        .executableTarget(name: "SwiftOfficeCLI", dependencies: ["SwiftOfficeCLIKit"]),
        .testTarget(name: "SwiftPPTXTests", dependencies: ["SwiftPPTX"], resources: [.copy("Fixtures")]),
        .testTarget(name: "SwiftDOCXTests", dependencies: ["SwiftDOCX"]),
        .testTarget(name: "SwiftXLSXTests", dependencies: ["SwiftXLSX"]),
        .testTarget(
            name: "SwiftOfficeTests",
            dependencies: ["SwiftOffice", "SwiftOfficeCLIKit"],
            resources: [.copy("Fixtures")]
        )
    ]
)
