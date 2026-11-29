import SwiftUI
import TNTCore

/// The settings shell: sidebar navigation, page header and the shared error
/// banner. Each page is a separate view in `Sources/TNTGo/Settings/` and
/// observes the sub-models it displays (`pencil`, `media`, `virtualAudio`)
/// directly, so their changes re-render only the page that shows them instead
/// of waiting for `AppModel`'s poll.
struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var selectedPage: SettingsPage? = .general

    private var currentPage: SettingsPage {
        selectedPage ?? .general
    }

    private var deviceConnected: Bool {
        model.touchConnected || model.trackpadConnected
    }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "display")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 9))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("TNT go")
                            .font(.headline)
                        Text("设置")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.top, 22)
                .padding(.bottom, 14)

                List(SettingsPage.allCases, selection: $selectedPage) { page in
                    HStack {
                        Label(page.title, systemImage: page.icon)
                        Spacer()
                        if page == .permissions && permissionsNeeded {
                            Image(systemName: "exclamationmark.circle.fill")
                                .foregroundStyle(.orange)
                                .accessibilityLabel("有需要处理的权限")
                        }
                    }
                    .tag(page)
                }
                .listStyle(.sidebar)

                HStack(spacing: 9) {
                    Circle()
                        .fill(deviceConnected ? Color.green : Color.secondary)
                        .frame(width: 7, height: 7)
                    Text(deviceConnected ? "TNT go 已连接" : "TNT go 未连接")
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 8)
                    if model.batteryConnected {
                        Label(
                            model.batteryPercentage.map { "\($0)%" } ?? "读取中",
                            systemImage: model.batterySymbolName
                        )
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .accessibilityLabel("TNT go 电量")
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .background(.quaternary.opacity(0.35))
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 190, max: 210)
        } detail: {
            VStack(spacing: 0) {
                HStack(spacing: 13) {
                    Image(systemName: currentPage.icon)
                        .font(.system(size: 21, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 42, height: 42)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(currentPage.title)
                            .font(.title2.weight(.semibold))
                        Text(currentPage.subtitle)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 22)

                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        pageContent

                        if let error = model.lastError {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.red)
                                .textSelection(.enabled)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: 660)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 760, idealWidth: 820, maxWidth: .infinity, minHeight: 560, idealHeight: 620, maxHeight: .infinity)
    }

    private var permissionsNeeded: Bool {
        !model.eventPostingGranted || !model.inputMonitoringGranted
    }

    @ViewBuilder
    private var pageContent: some View {
        switch currentPage {
        case .general:
            GeneralPage(model: model)
        case .keyboard:
            KeyboardPage(model: model)
        case .virtualKeyboard:
            VirtualKeyboardPage(model: model)
        case .touch:
            TouchPage(model: model)
        case .touchOrigin:
            TouchOriginPage(model: model)
        case .trackpad:
            TrackpadPage(model: model)
        case .pencil:
            PencilPage(model: model, pencil: model.pencil, pen: model.penStatus)
        case .devices:
            DevicesPage(
                model: model,
                pencil: model.pencil,
                virtualAudio: model.virtualAudio,
                media: model.media
            )
        case .permissions:
            PermissionsPage(model: model)
        }
    }
}
