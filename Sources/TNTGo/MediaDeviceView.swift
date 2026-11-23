import AVFoundation
import SwiftUI

struct MediaDeviceView: View {
    @ObservedObject var model: MediaDeviceModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text("摄像头与麦克风")
                    .font(.title2.weight(.semibold))
                Text("TNT go 使用标准 UVC 摄像头和 USB 音频，可在 FaceTime、会议软件及其他 Mac 应用中直接选择。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 20) {
                deviceSummary(
                    title: "摄像头",
                    name: model.cameraName,
                    connected: model.cameraConnected,
                    icon: "camera.fill"
                )
                deviceSummary(
                    title: "麦克风",
                    name: model.microphoneName,
                    connected: model.microphoneConnected,
                    icon: "mic.fill"
                )
            }

            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(.black)
                if model.cameraRunning {
                    CameraPreviewView(session: model.captureSession)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: model.cameraConnected ? "camera" : "camera.metering.none")
                            .font(.system(size: 32))
                        Text(model.cameraConnected ? "摄像头预览已关闭" : "未检测到 TNT go 摄像头")
                            .font(.callout)
                    }
                    .foregroundStyle(.white.opacity(0.65))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 280)

            HStack {
                Button(model.cameraRunning ? "停止预览" : "开始预览", systemImage: model.cameraRunning ? "stop.fill" : "play.fill") {
                    model.toggleCamera()
                }
                .disabled(!model.cameraConnected && !model.cameraRunning)
                if model.cameraPermissionDenied {
                    Button("摄像头权限设置") { model.openCameraSettings() }
                }
                Spacer()
                if model.cameraPermissionGranted {
                    Label("已授权", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.caption)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Button(model.microphoneRunning ? "停止麦克风测试" : "开始麦克风测试", systemImage: model.microphoneRunning ? "stop.fill" : "waveform") {
                        model.toggleMicrophone()
                    }
                    .disabled(!model.microphoneConnected && !model.microphoneRunning)
                    if model.microphonePermissionDenied {
                        Button("麦克风权限设置") { model.openMicrophoneSettings() }
                    }
                    Spacer()
                    Text(model.microphoneRunning ? "请对 TNT go 麦克风讲话" : "仅显示电平，不播放声音")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                MicrophoneLevelMeter(level: model.microphoneLevel)
                    .frame(height: 12)
            }

            if let error = model.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            Text("测试仅在手动开启后采集，关闭面板即停止；不保存或上传音视频。这里不会修改其他 App 的设备选择。")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 650, height: 650)
        .onDisappear { model.stopCapture() }
    }

    private func deviceSummary(title: String, name: String, connected: Bool, icon: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .frame(width: 24)
                .foregroundStyle(connected ? Color.accentColor : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(name).font(.callout.weight(.medium))
            }
            Image(systemName: connected ? "checkmark.circle.fill" : "xmark.circle")
                .foregroundStyle(connected ? .green : .secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MicrophoneLevelMeter: View {
    let level: Float

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(level > 0.85 ? Color.orange : Color.green)
                    .frame(width: geometry.size.width * CGFloat(level))
                    .animation(.easeOut(duration: 0.08), value: level)
            }
        }
        .accessibilityLabel("麦克风电平")
        .accessibilityValue("\(Int(level * 100))%")
    }
}

private struct CameraPreviewView: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> CameraPreviewNSView {
        CameraPreviewNSView(session: session)
    }

    func updateNSView(_ nsView: CameraPreviewNSView, context: Context) {}
}

private final class CameraPreviewNSView: NSView {
    private let previewLayer: AVCaptureVideoPreviewLayer

    init(session: AVCaptureSession) {
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        previewLayer.videoGravity = .resizeAspect
        super.init(frame: .zero)
        wantsLayer = true
        layer = previewLayer
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
