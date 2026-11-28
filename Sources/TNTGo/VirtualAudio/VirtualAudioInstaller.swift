import Foundation
import TNTCore

/// Copies the signed driver bundled inside this app into the system HAL
/// directory. macOS asks the user for administrator authorization, and
/// `coreaudiod` is restarted so the new plug-in is loaded.
///
/// The same routine also removes the previous BlackHole-based driver bundle,
/// because two generations of the same device with different UIDs must never be
/// installed side by side.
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

        let target = VirtualAudioIdentity.driverDirectory
        let bundle = VirtualAudioIdentity.driverBundleName
        let legacy = VirtualAudioIdentity.legacyDriverBundleName
        let command = [
            "/bin/mkdir -p \(shellQuote(target))",
            "/usr/bin/ditto \(shellQuote(driver.path)) \(shellQuote("\(target)/\(bundle)"))",
            // Remove the previous generation driver in the same authorized
            // step; leaving it installed would keep the retired device visible
            // and could make coreaudiod load two drivers that look related.
            "/bin/rm -rf \(shellQuote("\(target)/\(legacy)"))",
            "/usr/bin/killall coreaudiod",
        ].joined(separator: " && ")

        runAuthorized(command, completion: completion)
    }

    static func uninstall(completion: @escaping @MainActor (Result<Void, Error>) -> Void) {
        let target = VirtualAudioIdentity.driverDirectory
        let bundle = VirtualAudioIdentity.driverBundleName
        let legacy = VirtualAudioIdentity.legacyDriverBundleName
        let command = [
            "/bin/rm -rf \(shellQuote("\(target)/\(bundle)"))",
            "/bin/rm -rf \(shellQuote("\(target)/\(legacy)"))",
            "/usr/bin/killall coreaudiod",
        ].joined(separator: " && ")
        runAuthorized(command, completion: completion)
    }

    private static func runAuthorized(
        _ command: String,
        completion: @escaping @MainActor (Result<Void, Error>) -> Void
    ) {
        let source = "do shell script \"\(appleScriptEscape(command))\" with administrator privileges"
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

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func appleScriptEscape(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
