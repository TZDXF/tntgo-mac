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
        // The shared-memory ring and the HAL output unit that carries the
        // software-volume PCM to the physical TNT go speaker. The same C code
        // is compiled into the HAL plug-in bundle by
        // Scripts/build-virtual-audio.sh, so the driver and the app share one
        // ring definition.
        .target(
            name: "TNTGoRingC",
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
            dependencies: ["TNTCore", "TNTGoRingC"],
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
        // Exercises the shared ring the HAL plug-in and the app both use.
        .testTarget(name: "TNTGoRingTests", dependencies: ["TNTGoRingC"]),
    ]
)
