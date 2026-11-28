import Foundation
import TNTCore

/// Copies the signed driver bundled inside this app into the system HAL
/// directory. macOS asks the user for administrator authorization, and
/// `coreaudiod` is restarted so the new plug-in is loaded.
///
/// The same routine also removes the previous BlackHole-based driver bundle,
/// because two generations of the same device with different UIDs must never be
/// installed side by side. The command list itself lives in
/// `VirtualAudioInstallPlan` so it can be asserted in tests.
enum VirtualAudioInstaller {
    enum InstallError: LocalizedError {
        case driverNotBundled
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .driverNotBundled: return "App 中缺少虚拟音频驱动"
            case .failed(let detail): return detail
            }
        }
    }

    /// True when the app bundle carries the driver that should be installed.
    static var bundledDriverURL: URL? {
        Bundle.main.resourceURL?
            .appendingPathComponent(VirtualAudioIdentity.driverBundleName, isDirectory: true)
    }

    static func install(completion: @escaping @MainActor (Result<Void, Error>) -> Void) {
        guard let driver = bundledDriverURL else {
            Task { @MainActor in completion(.failure(InstallError.driverNotBundled)) }
            return
        }
        runAuthorized(
            VirtualAudioInstallPlan.install(sourcePath: driver.path),
            completion: completion
        )
    }

    /// Removes the installed driver. The caller (`VirtualAudioRouter.uninstall`)
    /// must have restored the default output first, otherwise the system would be
    /// pointing at a bundle that is about to vanish.
    static func uninstall(completion: @escaping @MainActor (Result<Void, Error>) -> Void) {
        runAuthorized(VirtualAudioInstallPlan.uninstall(), completion: completion)
    }

    private static func runAuthorized(
        _ commands: [String],
        completion: @escaping @MainActor (Result<Void, Error>) -> Void
    ) {
        let source = VirtualAudioInstallPlan.authorizedAppleScript(commands)
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            let errorPipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", source]
            process.standardError = errorPipe
            do {
                try process.run()
                process.waitUntilExit()
                let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
                let detail = String(data: errorData, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                Task { @MainActor in
                    if process.terminationStatus == 0 {
                        completion(.success(()))
                    } else {
                        completion(.failure(InstallError.failed(detail ?? "安装已取消")))
                    }
                }
            } catch {
                Task { @MainActor in completion(.failure(error)) }
            }
        }
    }
}
