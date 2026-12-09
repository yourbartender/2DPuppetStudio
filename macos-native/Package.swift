// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "2DPuppetStudio",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "2DPuppetStudio", targets: ["PuppetStudio2D"])
    ],
    targets: [
        .executableTarget(
            name: "PuppetStudio2D",
            path: "Sources/2DPuppetStudio"
        )
    ]
)
