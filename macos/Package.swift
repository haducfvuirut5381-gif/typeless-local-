// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TypelessLocal",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "TypelessLocal", targets: ["TypelessLocal"])
    ],
    targets: [
        .executableTarget(
            name: "TypelessLocal",
            path: "Sources/TypelessLocal",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon")
            ]
        )
    ]
)
