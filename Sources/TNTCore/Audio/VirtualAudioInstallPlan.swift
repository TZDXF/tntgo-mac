import Foundation

/// Authorized commands used after the app has downloaded, verified, and
/// installs the source-built TNT Go driver bundled in the app.
///
/// Kept as data (not a string built inline in the installer) so the exact
/// authorized command list can be asserted in tests: what is deleted, in which
/// order, and that only the known bundles are touched.
public enum VirtualAudioInstallPlan {
    /// The upstream BlackHole bundle version stayed unchanged across TNT Go
    /// shared-ring fixes. The build therefore records a deterministic source
    /// fingerprint; unlike a Mach-O comparison, relinking with a new UUID does
    /// not look like a driver update.
    public static func requiresDriverReplacement(
        installedSourceHash: String?,
        bundledSourceHash: String?
    ) -> Bool {
        guard let bundledSourceHash else { return false }
        return installedSourceHash != bundledSourceHash
    }

    /// Builds the install script: create the HAL directory, *replace* the
    /// installed bundle, drop both retired custom drivers, restart `coreaudiod`.
    ///
    /// `rm -rf` before `ditto` is deliberate. `ditto` merges into an existing
    /// directory, and a file left over from a previous version breaks the bundle
    /// seal (`a sealed resource is missing or invalid`), after which the driver
    /// host refuses to load the plug-in.
    public static func install(
        sourcePath: String,
        driverDirectory: String = VirtualAudioIdentity.driverDirectory
    ) -> [String] {
        let installed = "\(driverDirectory)/\(VirtualAudioIdentity.driverBundleName)"
        return [
            "/bin/mkdir -p \(shellQuote(driverDirectory))",
            "/bin/rm -rf \(shellQuote(installed))",
            "/usr/bin/ditto \(shellQuote(sourcePath)) \(shellQuote(installed))",
            "/usr/sbin/chown -R root:wheel \(shellQuote(installed))",
        ] + retiredDriverPaths(driverDirectory).map {
            "/bin/rm -rf \(shellQuote($0))"
        } + [
            "/usr/bin/killall coreaudiod",
        ]
    }

    /// Builds the removal script. The app restores the default output first (see
    /// `VirtualAudioRouter.uninstall`), so by the time this runs the system is
    /// already back on physical hardware.
    public static func uninstall(
        driverDirectory: String = VirtualAudioIdentity.driverDirectory
    ) -> [String] {
        [
            "/bin/rm -rf \(shellQuote("\(driverDirectory)/\(VirtualAudioIdentity.driverBundleName)"))",
        ] + retiredDriverPaths(driverDirectory).map {
            "/bin/rm -rf \(shellQuote($0))"
        } + [
            "/usr/bin/killall coreaudiod",
        ]
    }

    public static func retiredDriverPaths(_ driverDirectory: String) -> [String] {
        VirtualAudioIdentity.retiredDriverBundleNames.map {
            "\(driverDirectory)/\($0)"
        }
    }

    /// Wraps the command list into the single AppleScript statement that asks
    /// macOS for administrator authorization.
    public static func authorizedAppleScript(_ commands: [String]) -> String {
        let command = commands.joined(separator: " && ")
        return "do shell script \"\(appleScriptEscape(command))\" with administrator privileges"
    }

    /// Single-quotes a path for `/bin/zsh`, escaping embedded quotes through the
    /// ' -> '\'' idiom.
    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func appleScriptEscape(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
