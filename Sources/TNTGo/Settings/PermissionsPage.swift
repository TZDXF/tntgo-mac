import SwiftUI
import TNTCore

struct PermissionsPage: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
            SettingsCard("系统权限") {
                permissionRow(
                    title: "辅助功能",
                    detail: "控制点击、滚动和手势",
                    icon: "accessibility",
                    granted: model.eventPostingGranted,
                    action: model.requestEventPosting
                )
                Divider()
                permissionRow(
                    title: "输入监控",
                    detail: "读取 TNT go 触控板输入",
                    icon: "eye",
                    granted: model.inputMonitoringGranted,
                    action: model.requestInputMonitoring
                )
            }

            HStack(spacing: 12) {
                Label("修改权限后可刷新状态。", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("刷新状态", systemImage: "arrow.clockwise") { model.refresh() }
            }
        }
    }

    private func permissionRow(title: String, detail: String, icon: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            SettingsRows.deviceIcon(icon, connected: granted)
            SettingsRows.settingsLabel(title, detail: detail)
            Spacer()
            if granted {
                StatusBadge("已授权", color: .green, systemImage: "checkmark.circle.fill")
            } else {
                Button("打开设置", action: action)
            }
        }
    }
}
