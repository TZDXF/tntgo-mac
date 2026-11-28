import Foundation
import TNTCore

/// Copies the source-built TNT Go driver bundled inside the app into the HAL
/// directory with administrator authorization. The driver is BlackHole-derived
/// GPLv3 code; its source and license are included in the repository.
enum VirtualAudioInstaller {
    enum InstallError: LocalizedError {
        case driverNotBundled
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .driverNotBundled: return "App 中缺少 TNT Go 音频驱动"
            case .failed(let detail): return detail
            }
        }
    }

    static var bundledDriverURL: URL? {
        Bundle.main.resourceURL?
            .appendingPathComponent(VirtualAudioIdentity.driverBundleName, isDirectory: true)
    }

    static func install(completion: @escaping @MainActor (Result<Void, Error>) -> Void) {
        guard let driver = bundledDriverURL,
              FileManager.default.fileExists(atPath: driver.path) else {
            Task { @MainActor in completion(.failure(InstallError.driverNotBundled)) }
            return
        }
        runAuthorized(VirtualAudioInstallPlan.install(sourcePath: driver.path), completion: completion)
    }

    /// Restores physical output in the caller, then removes the current driver
    /// and every retired generation, including the stock BlackHole 2ch bundle.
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
