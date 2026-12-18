// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "LunaTVApp",
    platforms: [
        .macOS(.v13),
        .iOS(.v16)
    ],
    products: [
        .executable(name: "LunaTVApp", targets: ["LunaTVApp"])
    ],
    targets: [
        .executableTarget(
            name: "LunaTVApp",
            path: "Sources/LunaTVApp"
        )
    ]
)
