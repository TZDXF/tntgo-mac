import TNTCore

enum PencilButtonAction: String, CaseIterable, Identifiable {
    case none
    case rightClick
    case screenshot
    case spotlight
    case missionControl

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: "无操作"
        case .rightClick: "右键菜单"
        case .screenshot: "截图"
        case .spotlight: "Spotlight"
        case .missionControl: "调度中心"
        }
    }
}
