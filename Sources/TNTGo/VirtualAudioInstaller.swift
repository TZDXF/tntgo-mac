import Foundation

enum VirtualAudioInstaller {
    /// Copies the signed driver bundled inside this app into the system HAL
    /// directory. macOS asks the user for administrator authorization.
    static func install(completion: @escaping @MainActor (Result<Void, Error>) -> Void) {
        guard let driver = Bundle.main.resourceURL?
            .appendingPathComponent("TNTGoVirtualAudio.driver", isDirectory: true) else {
            Task { @MainActor in completion(.failure(InstallerError.driverNotBundled)) }
            return
        }
        let command = "/bin/mkdir -p /Library/Audio/Plug-Ins/HAL && "
            + "/usr/bin/ditto \(shellQuote(driver.path)) /Library/Audio/Plug-Ins/HAL/TNTGoVirtualAudio.driver && "
            + "/usr/bin/killall coreaudiod"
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
                        completion(.failure(InstallerError.failed(detail ?? "安装已取消")))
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

private enum InstallerError: LocalizedError {
    case driverNotBundled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .driverNotBundled: return "App 中缺少虚拟音频驱动"
        case .failed(let detail): return detail
        }
    }
}
