// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HongguoMac",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/beilunyang/openhongguo.git", exact: "0.4.1")
    ],
    targets: [
        .executableTarget(
            name: "HongguoMac",
            dependencies: [.product(name: "Openhongguo", package: "openhongguo")]
        )
    ]
)
