import SwiftUI
import TNTCore

/// Settings for the floating on-screen keyboard. Physical-keyboard shortcuts
/// stay on `KeyboardPage`; everything here drives the virtual panel only.
struct VirtualKeyboardPage: View {
    @ObservedObject var model: AppModel

    /// The diagnostics sheet is driven straight from the model report; setting
    /// `nil` (closing the sheet) clears the report on the model.
    private var diagnosticsReport: Binding<DiagnosticsReport?> {
        Binding(
            get: { model.imeCandidateDiagnostics.map(DiagnosticsReport.init) },
            set: { newValue in
                if newValue == nil { model.clearIMECandidateDiagnostics() }
            }
        )
    }

    var body: some View {
        Group {
            SettingsCard("虚拟键盘") {
                SettingsRows.settingsToggle(
                    "显示虚拟键盘",
                    detail: "iPhone 26 键布局（字母 / 123 / #+=），支持长按变体字符",
                    isOn: $model.virtualKeyboardVisible
                )
                Divider()
                HStack(alignment: .center, spacing: 16) {
                    SettingsRows.settingsLabel("重置悬浮面板", detail: "恢复默认位置和大小")
                    Spacer()
                    Button("重置", systemImage: "arrow.uturn.backward") {
                        model.resetVirtualPanels()
                    }
                }
                Text("拖动顶部移动，拖动底边缩放。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
            }

            SettingsCard("自动显示虚拟键盘") {
                SettingsRows.settingsToggle(
                    "聚焦输入框时自动显示",
                    isOn: $model.autoKeyboardEnabled
                )
                Divider()
                SettingsRows.settingsToggle(
                    "失焦后自动隐藏",
                    detail: "仅隐藏自动弹出的键盘",
                    isOn: $model.autoKeyboardHideOnFocusLoss
                )
                Divider()
                SettingsRows.settingsToggle(
                    "忽略外接键盘检查",
                    detail: "检测到实体键盘时也自动显示",
                    isOn: $model.autoKeyboardIgnoresExternalKeyboards
                )
                if let status = model.autoKeyboardStatus {
                    Divider()
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("需要辅助功能权限；不读取输入内容。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
            }

            SettingsCard("候选字栏") {
                SettingsRows.settingsToggle(
                    "显示候选字栏",
                    detail: "组词时候选词显示在键盘顶栏，点选即上屏",
                    isOn: $model.imeCandidateBarEnabled
                )
                Divider()
                HStack(alignment: .center, spacing: 16) {
                    SettingsRows.settingsLabel(
                        "候选窗诊断",
                        detail: "点击后 3 秒自动采样，期间请到文本框组词"
                    )
                    Spacer()
                    Button("诊断", systemImage: "stethoscope") {
                        model.runIMECandidateDiagnostics()
                    }
                    .disabled(model.isRunningIMECandidateDiagnostics)
                }
                if let countdown = model.imeCandidateDiagnosticsCountdown {
                    Text("\(countdown) 秒后扫描——请立刻到文本框组词，保持候选窗显示")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else if model.isRunningIMECandidateDiagnostics {
                    Text("正在扫描输入法窗口…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("运行时请保持候选窗显示；报告不会保存。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .sheet(item: diagnosticsReport) { report in
                DiagnosticsSheet(text: report.text)
            }
        }
    }
}

private struct DiagnosticsReport: Identifiable {
    let text: String
    var id: String { text }
}

private struct DiagnosticsSheet: View {
    let text: String
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("输入法候选窗诊断")
                    .font(.headline)
                Spacer()
                Button(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = true
                    Task {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        copied = false
                    }
                }
                .disabled(copied)
                Button("关闭") { dismiss() }
            }
            ScrollView {
                Text(text)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .frame(width: 560, height: 420)
    }
}
