import SwiftUI

struct SystemControlView: View {
    @ObservedObject var model: SystemControlModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: model.isMuted ? "speaker.slash" : "speaker.wave.2")
                Text("输出音量")
                Spacer()
                Text(model.volumeAvailable ? "\(Int((model.volume * 100).rounded()))%" : "不可调")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                NativeMenuButton(title: model.isMuted ? "取消静音" : "静音") {
                    model.toggleMute()
                }
                .disabled(!model.muteAvailable)
            }
            Slider(
                value: Binding(get: { model.volume }, set: { model.setVolume($0) }),
                in: 0...1
            )
            .disabled(!model.volumeAvailable)
            .accessibilityLabel("当前输出设备音量")
            Text(volumeDetail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if let title = model.virtualActionTitle {
                NativeMenuButton(title: model.virtualActionBusy ? "正在处理…" : title) {
                    model.performVirtualAudioAction()
                }
                .disabled(model.virtualActionBusy)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(width: 304)
    }

    private var volumeDetail: String {
        if let error = model.volumeError { return "\(model.outputName) · \(error)" }
        return model.outputDetail
    }
}

/// SwiftUI buttons embedded directly in NSMenuItem.view can let the menu
/// swallow their action. A native NSButton keeps mute independent from menu
/// selection, just like the slider above.
private struct NativeMenuButton: NSViewRepresentable {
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
