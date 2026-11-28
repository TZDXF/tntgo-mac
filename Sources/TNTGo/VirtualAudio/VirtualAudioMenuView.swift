import AppKit
import SwiftUI

/// Menu bar controls for the software-volume route.
///
/// The slider writes the volume into the app's own virtual device, where the HAL
/// plug-in applies it to the mixed PCM before the app forwards anything to the
/// physical speaker. That is why the control works on the TNT go USB speaker
/// even though the speaker itself exposes no usable volume property.
struct VirtualAudioMenuView: View {
    @ObservedObject var router: VirtualAudioRouter
    var onPrimaryAction: () -> Void
    var onDeactivate: () -> Void
    var onUninstall: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: router.isMuted ? "speaker.slash" : "speaker.wave.2")
                Text("TNT go 软件音量")
                Spacer()
                Text(router.volumeAvailable
                     ? "\(Int((router.volume * 100).rounded()))%"
                     : "不可调")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                NativeMenuButton(title: router.isMuted ? "取消静音" : "静音") {
                    router.toggleMute()
                }
                .disabled(!router.muteAvailable)
            }
            Slider(
                value: Binding(get: { router.volume }, set: { router.setVolume($0) }),
                in: 0...1
            )
            .disabled(!router.volumeAvailable)
            .accessibilityLabel("TNT go 软件音量")

            Text(router.isRouted
                 ? "音频输出已接管，音量和静音写入虚拟声卡层"
                 : router.statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                if router.isRouted {
                    NativeMenuButton(title: "停用并切回 USB 扬声器") { onDeactivate() }
                } else {
                    NativeMenuButton(title: primaryTitle) { onPrimaryAction() }
                        .disabled(!router.canActivate && router.canInstall == false)
                }
                if router.installedDriverPresent {
                    NativeMenuButton(title: "卸载驱动…") { onUninstall() }
                        .disabled(router.uninstallInFlight)
                }
            }
            if router.isReachableButNotDefault {
                Text("也可以直接在系统声音设置中选择「TNT go 软件音量」作为输出。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(width: 320)
    }

    private var primaryTitle: String {
        if !router.virtualDevicePresent {
            return router.canInstall ? "安装软件音量驱动" : "App 中缺少驱动"
        }
        return router.canActivate ? "启用 TNT go 软件音量" : "等待设备"
    }
}

private extension VirtualAudioRouter {
    /// Installed and usable, but the system default output is not it.
    var isReachableButNotDefault: Bool {
        virtualDevicePresent && physicalSpeakerPresent && !isRouted
    }
}

/// SwiftUI buttons embedded directly in `NSMenuItem.view` can let the menu
/// swallow their action; a native `NSButton` keeps clicks independent of menu
/// selection.
struct NativeMenuButton: NSViewRepresentable {
    let title: String
    let action: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(action: action)
    }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(
            title: title,
            target: context.coordinator,
            action: #selector(Coordinator.performAction)
        )
        button.isBordered = false
        button.font = .systemFont(ofSize: NSFont.systemFontSize)
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        button.title = title
        context.coordinator.action = action
    }

    final class Coordinator: NSObject {
        var action: () -> Void

        init(action: @escaping () -> Void) {
            self.action = action
        }

        @objc func performAction() {
            action()
        }
    }
}
