import AppKit
import Combine
import SwiftUI
import TNTCore

struct PencilDrawingBoard: View {
    let samples: PassthroughSubject<PenInputSample, Never>
    let sample: PenInputSample?
    let pressure: UInt16
    let isActive: Bool
    let isInRange: Bool

    @State private var clearRequest = 0
    @State private var undoRequest = 0

    private var normalizedPressure: Double {
        min(max(Double(pressure) / Double(PenReport.maximumPressure), 0), 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("在画板内书写，笔迹粗细会随笔尖压力实时变化")
                        .font(.callout)
                    Text("轻压画细线，重压画粗线；也可使用鼠标检查画板（无压感）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button("撤销", systemImage: "arrow.uturn.backward") {
                    undoRequest += 1
                }
                .controlSize(.small)
                Button("清空", systemImage: "trash") {
                    clearRequest += 1
                }
                .controlSize(.small)
            }

            PencilCanvasRepresentable(
                samples: samples,
                clearRequest: clearRequest,
                undoRequest: undoRequest
            )
            .frame(height: 270)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
            }
            .accessibilityLabel("手写笔压感画板")

            VStack(spacing: 7) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(isActive ? Color.green : (isInRange ? Color.orange : Color.secondary))
                        .frame(width: 7, height: 7)
                    Text(isActive ? "正在书写" : (isInRange ? "笔尖悬停" : "等待笔输入"))
                        .font(.caption.weight(.medium))
                    Spacer()
                    Text("压感")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("\(pressure) / \(PenReport.maximumPressure)")
                        .font(.caption.monospacedDigit())
                    Text("(\(Int((normalizedPressure * 100).rounded()))%)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 46, alignment: .trailing)
                }
                ProgressView(value: normalizedPressure)
                    .progressViewStyle(.linear)
                    .tint(.accentColor)
                    .accessibilityLabel("当前笔尖压力")
                    .accessibilityValue("\(pressure)，共 \(PenReport.maximumPressure)")
                HStack {
                    Text(sample.map { "数字化仪坐标  \($0.x), \($0.y)" } ?? "数字化仪坐标  —, —")
                    Spacer()
                    Text("压力范围 0–4095")
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
    }
}

private struct PencilCanvasRepresentable: NSViewRepresentable {
    final class Coordinator {
        var subscription: AnyCancellable?
    }

    let samples: PassthroughSubject<PenInputSample, Never>
    let clearRequest: Int
    let undoRequest: Int

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> PencilCanvasView {
        let view = PencilCanvasView()
        view.clearRequest = clearRequest
        view.undoRequest = undoRequest
        context.coordinator.subscription = samples.sink { [weak view] sample in
            view?.consume(sample)
        }
        return view
    }

    func updateNSView(_ view: PencilCanvasView, context: Context) {
        if clearRequest != view.clearRequest {
            view.clearRequest = clearRequest
            view.clear()
        }
        if undoRequest != view.undoRequest {
            view.undoRequest = undoRequest
            view.undo()
        }
    }
}

private final class PencilCanvasView: NSView {
    private struct StrokePoint {
        let location: CGPoint
        let pressure: CGFloat
    }

    private struct Stroke {
        var points: [StrokePoint]
    }

    var clearRequest = 0
    var undoRequest = 0

    private var strokes: [Stroke] = []
    private var activeStrokeIndex: Int?
    private var lastSampleID: UInt64?
    private var hoverLocation: CGPoint?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .crosshair)
    }

    func clear() {
        strokes.removeAll()
        activeStrokeIndex = nil
        needsDisplay = true
    }

    func undo() {
        guard !strokes.isEmpty else { return }
        strokes.removeLast()
        activeStrokeIndex = nil
        needsDisplay = true
    }

    func consume(_ sample: PenInputSample?) {
        guard let sample, sample.id != lastSampleID else { return }
        lastSampleID = sample.id

        let location = localPoint(for: sample.point)
        let isInside = location.map { bounds.contains($0) } ?? false
        hoverLocation = isInside ? location : nil

        switch sample.phase {
        case .hover, .ended:
            activeStrokeIndex = nil
        case .drawing:
            guard let location, isInside else {
                activeStrokeIndex = nil
                needsDisplay = true
                return
            }
            let pressure = min(max(CGFloat(sample.pressure) / CGFloat(PenReport.maximumPressure), 0), 1)
            let point = StrokePoint(location: location, pressure: pressure)
            if let index = activeStrokeIndex, strokes.indices.contains(index) {
                strokes[index].points.append(point)
            } else {
                strokes.append(Stroke(points: [point]))
                activeStrokeIndex = strokes.index(before: strokes.endIndex)
            }
        }
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard event.subtype != .tabletPoint else { return }
        activeStrokeIndex = nil
        appendMousePoint(with: event, pressure: 0.25)
    }

    override func mouseDragged(with event: NSEvent) {
        guard event.subtype != .tabletPoint else { return }
        appendMousePoint(with: event, pressure: 0.25)
    }

    override func mouseUp(with event: NSEvent) {
        guard event.subtype != .tabletPoint else { return }
        activeStrokeIndex = nil
    }

    private func appendMousePoint(with event: NSEvent, pressure: CGFloat) {
        let location = convert(event.locationInWindow, from: nil)
        guard bounds.contains(location) else {
            activeStrokeIndex = nil
            return
        }
        let point = StrokePoint(location: location, pressure: pressure)
        if let index = activeStrokeIndex, strokes.indices.contains(index) {
            strokes[index].points.append(point)
        } else {
            strokes.append(Stroke(points: [point]))
            activeStrokeIndex = strokes.index(before: strokes.endIndex)
        }
        needsDisplay = true
    }

    private func localPoint(for point: InputPoint) -> CGPoint? {
        guard let window else { return nil }
        // DisplayMapper and CGEvent use top-left global coordinates, while
        // AppKit window conversion uses the primary screen's bottom-left space.
        let primaryScreenHeight = NSScreen.screens.first?.frame.maxY ?? 0
        let screenPoint = NSPoint(x: point.x, y: primaryScreenHeight - point.y)
        return convert(window.convertPoint(fromScreen: screenPoint), from: nil)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        drawGrid()

        NSColor.labelColor.setStroke()
        NSColor.labelColor.setFill()
        for stroke in strokes {
            draw(stroke)
        }

        if strokes.isEmpty {
            let text = "用笔在此处书写，感受压感变化" as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: attributes)
        }

        if let hoverLocation {
            let ring = NSBezierPath(ovalIn: NSRect(x: hoverLocation.x - 3, y: hoverLocation.y - 3, width: 6, height: 6))
            NSColor.controlAccentColor.withAlphaComponent(0.65).setStroke()
            ring.lineWidth = 1
            ring.stroke()
        }
    }

    private func drawGrid() {
        NSColor.separatorColor.withAlphaComponent(0.2).setFill()
        let spacing: CGFloat = 24
        var x = spacing
        while x < bounds.maxX {
            var y = spacing
            while y < bounds.maxY {
                NSRect(x: x - 0.5, y: y - 0.5, width: 1, height: 1).fill()
                y += spacing
            }
            x += spacing
        }
    }

    private func draw(_ stroke: Stroke) {
        guard let first = stroke.points.first else { return }
        if stroke.points.count == 1 {
            drawDot(at: first.location, pressure: first.pressure)
            return
        }

        for index in 1..<stroke.points.count {
            let previous = stroke.points[index - 1]
            let current = stroke.points[index]
            let path = NSBezierPath()
            path.move(to: previous.location)
            path.line(to: current.location)
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.lineWidth = lineWidth(for: (previous.pressure + current.pressure) / 2)
            path.stroke()
        }
    }

    private func drawDot(at location: CGPoint, pressure: CGFloat) {
        let width = lineWidth(for: pressure)
        NSBezierPath(ovalIn: NSRect(x: location.x - width / 2, y: location.y - width / 2, width: width, height: width)).fill()
    }

    private func lineWidth(for pressure: CGFloat) -> CGFloat {
        1 + pressure * 15
    }
}
