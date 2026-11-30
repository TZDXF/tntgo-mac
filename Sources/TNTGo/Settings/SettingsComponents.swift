import SwiftUI
import TNTCore

/// Navigation entries for the settings window. Private to the settings shell.
enum SettingsPage: String, CaseIterable, Identifiable {
    case general
    case keyboard
    case virtualKeyboard
    case touch
    case touchOrigin
    case trackpad
    case pencil
    case devices
    case permissions

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "通用"
        case .keyboard: "键盘"
        case .virtualKeyboard: "虚拟键盘"
        case .touch: "触屏"
        case .touchOrigin: "触控原点"
        case .trackpad: "触控板"
        case .pencil: "手写笔"
        case .devices: "设备"
        case .permissions: "权限"
        }
    }

    var subtitle: String {
        switch self {
        case .general: "启动与手势"
        case .keyboard: "实体键盘"
        case .virtualKeyboard: "悬浮键盘与自动显示"
        case .touch: "触屏模式与手势"
        case .touchOrigin: "悬浮触控板与指针速度"
        case .trackpad: "指针、滚动与手势"
        case .pencil: "连接、输入与笔键"
        case .devices: "设备状态与音视频"
        case .permissions: "输入控制权限"
        }
    }

    var icon: String {
        switch self {
        case .general: "gearshape"
        case .keyboard: "keyboard"
        case .virtualKeyboard: "keyboard.badge.ellipsis"
        case .touch: "hand.draw"
        case .touchOrigin: "rectangle.and.hand.point.up.left"
        case .trackpad: "computermouse"
        case .pencil: "pencil.tip"
        case .devices: "display"
        case .permissions: "lock.shield"
        }
    }
}

/// The card container every settings page composes from.
struct SettingsCard<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
                .padding(.bottom, 2)
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 0.5)
        }
    }
}

/// The capsule status badge used across the settings pages.
struct StatusBadge: View {
    let title: String
    let color: Color
    let systemImage: String

    init(_ title: String, color: Color, systemImage: String) {
        self.title = title
        self.color = color
        self.systemImage = systemImage
    }

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.caption.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(color.opacity(0.1), in: Capsule())
    }
}

/// Row builders shared by every settings page. Pages own their specialized
/// rows (shortcuts, battery details, pencil actions) privately.
enum SettingsRows {
    static func settingsLabel(_ title: String, detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.body)
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    static func settingsToggle(_ title: String, detail: String? = nil, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 16) {
            settingsLabel(title, detail: detail)
            Spacer(minLength: 16)
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(title)
        }
    }

    /// A menu-style choice row for gestures whose action the user can swap
    /// (values are the raw strings persisted by AppModel).
    static func pickerRow(
        _ title: String,
        detail: String? = nil,
        options: [(label: String, value: String)],
        selection: Binding<String>
    ) -> some View {
        HStack(alignment: .center, spacing: 16) {
            settingsLabel(title, detail: detail)
            Spacer(minLength: 16)
            Picker(title, selection: selection) {
                ForEach(options, id: \.value) { option in
                    Text(option.label).tag(option.value)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .accessibilityLabel(title)
        }
    }

    static func speedRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(title)
                Spacer()
                HStack(spacing: 2) {
                    Text(value.wrappedValue, format: .number.precision(.fractionLength(1)))
                        .monospacedDigit()
                    Text("×")
                }
                .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
                .labelsHidden()
        }
    }

    static func gestureRow(_ title: String, detail: String, systemImage: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
            Text(title)
                .font(.callout)
            Spacer()
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }

    static func deviceIcon(_ icon: String, connected: Bool) -> some View {
        Image(systemName: icon)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(connected ? Color.accentColor : Color.secondary)
            .frame(width: 34, height: 34)
            .background(
                (connected ? Color.accentColor : Color.secondary).opacity(0.1),
                in: RoundedRectangle(cornerRadius: 8)
            )
    }

    /// The explanatory caption used throughout the cards: small, secondary,
    /// with consistent line spacing that still wraps.
    static func captionNote(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }
}
