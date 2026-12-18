// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HongguoMac",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(
            url: "https://github.com/begin2023/openhongguo.git",
            revision: "fca3bb63d2b3737faa6abca904b5798b52c4ccac"
        )
    ],
    targets: [
        .executableTarget(
            name: "HongguoMac",
            dependencies: [.product(name: "Openhongguo", package: "openhongguo")],
            path: "Sources",
            exclude: ["GuoguoIOS", "GuoguoMediaC", "PhoneApp"]
        ),
        .testTarget(
            name: "PlaybackTests",
            dependencies: ["HongguoMac", .product(name: "Openhongguo", package: "openhongguo")]
        )
    ]
)
