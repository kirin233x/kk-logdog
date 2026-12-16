// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "KKLogDog",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "KKLogDog", targets: ["KKLogDog"]),
    ],
    targets: [
        // 纯 Foundation 的核心：解析、过滤、存储、导出（可单测，可在 Linux 编译）
        .target(name: "LogDogCore"),
        // macOS App：SwiftUI + AppKit
        .executableTarget(
            name: "KKLogDog",
            dependencies: ["LogDogCore"]
        ),
        .testTarget(name: "LogDogCoreTests", dependencies: ["LogDogCore"]),
    ]
)
