import Combine
import SwiftUI
import TNTCore

/// Keeps contact and gesture updates local to the preview.
@MainActor
final class TrackpadContactPreviewModel: ObservableObject {
    @Published private(set) var positions: [UInt8: InputPoint] = [:]
    @Published private(set) var lastGesture: TrackpadGesture?

    func update(positions: [UInt8: InputPoint], recognizedGesture: TrackpadGesture?) {
        if positions != self.positions { self.positions = positions }
        if let recognizedGesture, recognizedGesture != lastGesture {
            lastGesture = recognizedGesture
        }
    }

    func reset() {
        if !positions.isEmpty { positions = [:] }
        if lastGesture != nil { lastGesture = nil }
    }
}

struct TrackpadContactPreview: View {
    @ObservedObject var status: TrackpadContactPreviewModel
    let enabled: Bool
    @Binding var isDebugging: Bool

    private var contacts: [(key: UInt8, value: InputPoint)] {
        status.positions.sorted { $0.key < $1.key }
    }

    var body: some View {
        SettingsCard("触控演示") {
            HStack(spacing: 16) {
                SettingsRows.settingsLabel(
                    "手势调试",
                    detail: isDebugging ? "触控板操作已暂停。按 Esc 或离开此页可恢复。" : "暂停触控板操作，继续显示触点和识别到的手势。"
                )
                Spacer()
                if isDebugging {
                    Button("结束调试") { isDebugging = false }
                        .keyboardShortcut(.cancelAction)
                } else {
                    Button("开始调试") { isDebugging = true }
                        .disabled(!enabled)
                }
            }
            Divider()

            HStack {
                Text("最近手势")
                    .foregroundStyle(.secondary)
                Spacer()
                Text(status.lastGesture?.displayName ?? "等待触发")
                    .fontWeight(.medium)
                    .foregroundStyle(status.lastGesture == nil ? Color.secondary : Color.accentColor)
            }
            .font(.callout)
            .accessibilityElement(children: .combine)

            ZStack {
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color(nsColor: .windowBackgroundColor))
                    .strokeBorder(.quaternary, lineWidth: 1)

                ZStack {
                    grid
                    GeometryReader { geometry in
                        ForEach(contacts, id: \.key) { contact in
                            Text("\(contact.key)")
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 22, height: 22)
                                .background(Color.accentColor, in: Circle())
                                .overlay { Circle().strokeBorder(.white.opacity(0.7), lineWidth: 1) }
                                .position(location(for: contact.value, in: geometry.size))
                        }
                    }
                }
                .padding(16)
                .accessibilityHidden(true)

                if status.positions.isEmpty {
                    Text(enabled ? "用一根或多根手指触摸 TNT go 触控板" : "触控板已关闭")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .aspectRatio(TouchpadReport.maximumX / TouchpadReport.maximumY, contentMode: .fit)
            .frame(maxWidth: 360)
            .frame(maxWidth: .infinity)

            HStack {
                Text("\(status.positions.count) 个触点")
                    .fontWeight(.medium)
                    .monospacedDigit()
                Spacer()
                Text("设备坐标 · 左上角为原点")
                    .foregroundStyle(.secondary)
            }
            .font(.caption)

            if !status.positions.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 142), alignment: .leading)]) {
                    ForEach(contacts, id: \.key) { contact in
                        HStack(spacing: 6) {
                            Text("#\(contact.key)")
                                .foregroundStyle(Color.accentColor)
                                .fontWeight(.semibold)
                                .frame(width: 24, alignment: .leading)
                            Text("X \(Int(contact.value.x), format: .number.grouping(.never))")
                                .frame(width: 45, alignment: .leading)
                            Text("Y \(Int(contact.value.y), format: .number.grouping(.never))")
                        }
                        .font(.caption.monospaced())
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    private var grid: some View {
        Canvas { context, size in
            var lines = Path()
            for fraction in [0.25, 0.5, 0.75] {
                let x = size.width * fraction
                let y = size.height * fraction
                lines.move(to: CGPoint(x: x, y: 0))
                lines.addLine(to: CGPoint(x: x, y: size.height))
                lines.move(to: CGPoint(x: 0, y: y))
                lines.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(lines, with: .color(Color(nsColor: .separatorColor)), lineWidth: 0.5)
        }
    }

    private func location(for point: InputPoint, in size: CGSize) -> CGPoint {
        CGPoint(
            x: size.width * min(max(point.x / TouchpadReport.maximumX, 0), 1),
            y: size.height * min(max(point.y / TouchpadReport.maximumY, 0), 1)
        )
    }
}
