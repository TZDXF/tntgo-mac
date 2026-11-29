// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "TNTGoMac",
    platforms: [.macOS(.v27)],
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
        // Scripts/build-blackhole.sh, so the driver and the app share one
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
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("IOKit"),
            ]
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
    ],
    // Tools 6.4 defaults to the Swift 6 language mode; the AppKit-heavy
    // codebase predates strict concurrency and stays on v5 for now.
    swiftLanguageModes: [.v5]
)
