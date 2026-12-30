// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Patan",
    platforms: [.macOS("27.0")],
    dependencies: [
        .package(url: "https://github.com/dduan/TOMLDecoder", .upToNextMinor(from: "0.4.5")),
    ],
    targets: [
        // OS の UI に依存しないロジック
        .target(name: "PatanCore", dependencies: [.product(name: "TOMLDecoder", package: "TOMLDecoder")]),
        // macOS の非公開 API との境界。例外を捕まえるため Objective-C で書く
        .target(name: "PatanBridge"),
        // AppKit / SwiftUI によるアプリ本体
        .executableTarget(
            name: "Patan",
            dependencies: ["PatanCore", "PatanBridge"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(name: "PatanCoreTests", dependencies: ["PatanCore"]),
        .testTarget(
            name: "PatanTests",
            dependencies: ["Patan", "PatanCore", "PatanBridge"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
    ]
)
