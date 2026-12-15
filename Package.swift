// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "mac-sound-mixer",
    platforms: [
        .macOS(.v15),
    ],
    targets: [
        .target(
            name: "MixerCore"
        ),
        .executableTarget(
            name: "MacSoundMixer",
            dependencies: [
                "MixerCore",
            ]
        ),
        .testTarget(
            name: "MixerCoreTests",
            dependencies: [
                "MixerCore",
            ]
        ),
    ]
)
