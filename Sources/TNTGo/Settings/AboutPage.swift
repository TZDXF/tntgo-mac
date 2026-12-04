import SwiftUI
import Sparkle

struct AboutPage: View {
    let updates: SPUStandardUpdaterController
    @State private var automaticChecks = true
    @State private var automaticDownloads = true
    @State private var canCheck = false

    var body: some View {
        SettingsCard("TNT go for macOS") {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 13))
                VStack(alignment: .leading, spacing: 3) {
                    Text("TNT go")
                        .font(.title3.weight(.semibold))
                    Text("版本 \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .accessibilityElement(children: .combine)
            Text("为 Smartisan TNT go 有线版提供触控、键盘快捷键、手写笔支持和扬声器音量控制。")
            Divider()
            Link("GitHub 发布记录", destination: URL(string: "https://github.com/TZDXF/tntgo-mac/releases")!)
        }

        SettingsCard("软件更新") {
            Toggle("自动检查更新", isOn: Binding(
                get: { automaticChecks },
                set: { updates.updater.automaticallyChecksForUpdates = $0 }
            ))
            Toggle("自动下载并安装更新", isOn: Binding(
                get: { automaticDownloads },
                set: { updates.updater.automaticallyDownloadsUpdates = $0 }
            ))
            .disabled(!automaticChecks)
            Button("检查更新…") { updates.checkForUpdates(nil) }
                .disabled(!canCheck)
        }
        .onReceive(updates.updater.publisher(for: \.automaticallyChecksForUpdates)) { automaticChecks = $0 }
        .onReceive(updates.updater.publisher(for: \.automaticallyDownloadsUpdates)) { automaticDownloads = $0 }
        .onReceive(updates.updater.publisher(for: \.canCheckForUpdates)) { canCheck = $0 }

        SettingsCard("开源组件") {
            Text("TNT Go 虚拟音频驱动基于 Existential Audio 的 BlackHole 0.7.1，按 GNU GPL v3 许可分发。")
            if let url = URL(string: "https://github.com/ExistentialAudio/BlackHole") {
                Link("查看 BlackHole 项目", destination: url)
            }
        }
    }
}
