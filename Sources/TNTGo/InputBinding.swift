import SwiftUI
import TNTCore

/// Raw values are stored in user defaults, including the original tap preferences.
enum InputCommand: String, CaseIterable {
    case none, spotlight, notificationCenter, missionControl, appExpose, showDesktop, launchpad

    var title: String {
        switch self {
        case .none: "无动作"
        case .spotlight: "Spotlight"
        case .notificationCenter: "通知中心"
        case .missionControl: "调度中心"
        case .appExpose: "当前应用的所有窗口"
        case .showDesktop: "显示桌面"
        case .launchpad: "启动台 / App 库"
        }
    }

    var binding: TrackpadGestureBinding {
        switch self {
        case .none: .none
        case .spotlight: .system(.spotlight)
        case .notificationCenter: .system(.notificationCenter)
        case .missionControl: .system(.missionControl)
        case .appExpose: .system(.appExpose)
        case .showDesktop: .system(.showDesktop)
        case .launchpad: .system(.launchpad)
        }
    }

    static var options: [(label: String, value: String)] {
        allCases.map { ($0.title, $0.rawValue) }
    }
}

enum InputTrigger: String {
    case back, search, apps, capture
    case threeUp, threeDown, threeLeft, threeRight, fourLeft, fourRight

    var label: String {
        switch self {
        case .back: "Esc 返回键"
        case .search: "F1"
        case .apps: "F2"
        case .capture: "F12"
        case .threeUp: "三指上滑"
        case .threeDown: "三指下滑"
        case .threeLeft: "三指左滑"
        case .threeRight: "三指右滑"
        case .fourLeft: "四指左滑"
        case .fourRight: "四指右滑"
        }
    }

    var defaultTitle: String {
        switch self {
        case .back: "返回"
        case .search: "Spotlight"
        case .apps: "切换应用"
        case .capture: "截图"
        case .threeUp: "调度中心"
        case .threeDown: "显示桌面"
        case .threeLeft: "上一个应用"
        case .threeRight: "下一个应用"
        case .fourLeft: "左侧桌面"
        case .fourRight: "右侧桌面"
        }
    }

    init?(keyboard: TNTGoKeyboardAction) {
        switch keyboard {
        case .back: self = .back
        case .spotlight: self = .search
        case .applicationSwitcher: self = .apps
        case .screenshot: self = .capture
        default: return nil
        }
    }

    init?(touch: SystemAction) {
        switch touch {
        case .missionControl: self = .threeUp
        case .showDesktop: self = .threeDown
        case .switchApplication(.left): self = .threeLeft
        case .switchApplication(.right): self = .threeRight
        case .switchDesktop(.left): self = .fourLeft
        case .switchDesktop(.right): self = .fourRight
        default: return nil
        }
    }
}

struct TrackpadBindingOption {
    let gesture: TrackpadGesture
    let label: String
    let defaultTitle: String

    static let options = [
        Self(gesture: .threeFingerSwipeUp, label: "三指上滑", defaultTitle: "调度中心"),
        Self(gesture: .threeFingerSwipeDown, label: "三指下滑", defaultTitle: "当前应用的所有窗口"),
        Self(gesture: .threeFingerSwipeHorizontal, label: "三指横滑", defaultTitle: "切换桌面"),
        Self(gesture: .fourFingerSwipeUp, label: "四指上滑", defaultTitle: "调度中心"),
        Self(gesture: .fourFingerSwipeDown, label: "四指下滑", defaultTitle: "无动作"),
        Self(gesture: .fourFingerSwipeHorizontal, label: "四指横滑", defaultTitle: "切换桌面"),
        Self(gesture: .fourFingerPinch, label: "四指捏合", defaultTitle: "启动台 / App 库"),
        Self(gesture: .fourFingerSpread, label: "四指张开", defaultTitle: "显示桌面"),
    ]
}

struct InputBindingRow: View {
    @ObservedObject var model: AppModel
    let key: String
    let label: String
    let defaultTitle: String

    init(model: AppModel, trigger: InputTrigger) {
        self.model = model
        key = trigger.rawValue
        label = trigger.label
        defaultTitle = trigger.defaultTitle
    }

    init(model: AppModel, option: TrackpadBindingOption) {
        self.model = model
        key = option.gesture.rawValue
        label = option.label
        defaultTitle = option.defaultTitle
    }

    var body: some View {
        SettingsRows.pickerRow(label,
            options: [("默认（\(defaultTitle)）", "default")] + InputCommand.options,
            selection: Binding(
                get: { model.inputBindings[key].flatMap(InputCommand.init(rawValue:))?.rawValue ?? "default" },
                set: { model.inputBindings[key] = InputCommand(rawValue: $0)?.rawValue }
            ))
    }
}
