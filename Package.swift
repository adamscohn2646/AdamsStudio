// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Atelier",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "StudioCore", targets: ["StudioCore"]),
        .library(name: "StudioEngine", targets: ["StudioEngine"]),
        .library(name: "StudioExtensions", targets: ["StudioExtensions"]),
        .library(name: "StudioUI", targets: ["StudioUI"]),
        .executable(name: "Atelier", targets: ["AtelierApp"])
    ],
    dependencies: [
        .package(url: "https://github.com/grpc/grpc-swift.git", from: "1.27.0"),
        .package(url: "https://github.com/apple/swift-protobuf.git", from: "1.27.0"),
        .package(url: "https://github.com/google/flatbuffers.git", revision: "c92e78a9f841a6110ec27180d68d1f7f2afda21d")
    ],
    targets: [
        .target(
            name: "DrawThingsWire",
            dependencies: [
                .product(name: "GRPC", package: "grpc-swift"),
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
                .product(name: "FlatBuffers", package: "flatbuffers")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .target(
            name: "StudioCore",
            dependencies: [],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "StudioEngine",
            dependencies: [
                "StudioCore",
                "DrawThingsWire",
                .product(name: "GRPC", package: "grpc-swift"),
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
                .product(name: "FlatBuffers", package: "flatbuffers")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "StudioExtensions",
            dependencies: ["StudioCore", "StudioEngine"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "StudioUI",
            dependencies: ["StudioCore", "StudioEngine", "StudioExtensions"],
            resources: [
                .process("Resources")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "AtelierApp",
            dependencies: ["StudioCore", "StudioEngine", "StudioExtensions", "StudioUI"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "AtelierTests",
            dependencies: ["StudioCore", "StudioEngine", "StudioExtensions", "StudioUI", "DrawThingsWire"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
