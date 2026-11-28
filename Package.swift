// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TNTGoMac",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "TNTCore", targets: ["TNTCore"]),
        .executable(name: "tntgo-probe", targets: ["tntgo-probe"]),
        .executable(name: "TNTGo", targets: ["TNTGo"]),
    ],
    targets: [
        .target(name: "TNTCore"),
        // AUHAL loopback from the TNT Go (BlackHole-derived) input to the physical
        // TNT go USB speaker. The driver applies volume/mute before
        // the app receives the PCM.
        .target(
            name: "TNTAudioRouterC",
            linkerSettings: [
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AudioUnit"),
                .linkedFramework("CoreAudio"),
            ]
        ),
        .executableTarget(
            name: "tntgo-probe",
            dependencies: ["TNTCore"],
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .executableTarget(
            name: "TNTGo",
            dependencies: ["TNTCore", "TNTAudioRouterC"],
            linkerSettings: [
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("IOBluetooth"),
                .linkedFramework("IOKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("SystemExtensions"),
            ]
        ),
        .testTarget(name: "TNTCoreTests", dependencies: ["TNTCore"]),
    ]
)
