@preconcurrency import AVFoundation
import Foundation

@MainActor
final class MediaDeviceModel: NSObject, ObservableObject {
    @Published private(set) var cameraConnected = false
    @Published private(set) var microphoneConnected = false
    @Published private(set) var cameraName = "未连接"
    @Published private(set) var microphoneName = "未连接"
    @Published private(set) var cameraPermissionGranted = false
    @Published private(set) var microphonePermissionGranted = false
    @Published private(set) var cameraRunning = false
    @Published private(set) var microphoneRunning = false
    @Published private(set) var microphoneLevel: Float = 0
    @Published var lastError: String?

    var captureSession: AVCaptureSession { pipeline.cameraSession }

    private static let cameraModelID = "UVC Camera VendorID_3034 ProductID_1383"
    private static let microphoneIDPrefix = "AppleUSBAudioEngine:deltainno:Smartisan TNT go:"

    private let permissions = PermissionManager()
    private let pipeline = MediaCapturePipeline()
    private var observers: [NSObjectProtocol] = []
    private var cameraDevice: AVCaptureDevice?
    private var microphoneDevice: AVCaptureDevice?
    private var wantsCamera = false
    private var wantsMicrophone = false
    // Permission prompts complete long after they were requested. Bumped on
    // every stop/toggle/device change, the token lets a stale completion fall
    // through instead of restarting capture on a panel the user already
    // closed (the camera light staying on).
    private var captureGeneration = 0

    private func invalidatePendingAccessRequests() {
        captureGeneration += 1
    }

    override init() {
        super.init()
        pipeline.onLevel = { [weak self] level in
            Task { @MainActor in
                if self?.wantsMicrophone == true {
                    self?.microphoneLevel = level
                }
            }
        }
        refresh()
        observeDevices()
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    var cameraPermissionDenied: Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        return status == .denied || status == .restricted
    }

    var microphonePermissionDenied: Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        return status == .denied || status == .restricted
    }

    func refresh() {
        let cameras: [AVCaptureDevice]
        if #available(macOS 14.0, *) {
            cameras = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.external, .builtInWideAngleCamera],
                mediaType: .video,
                position: .unspecified
            ).devices
        } else {
            cameras = AVCaptureDevice.devices(for: .video)
        }
        let microphones: [AVCaptureDevice]
        if #available(macOS 14.0, *) {
            microphones = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.microphone],
                mediaType: .audio,
                position: .unspecified
            ).devices
        } else {
            microphones = AVCaptureDevice.devices(for: .audio)
        }

        let oldCameraID = cameraDevice?.uniqueID
        let oldMicrophoneID = microphoneDevice?.uniqueID
        cameraDevice = cameras.first { $0.modelID == Self.cameraModelID }
        microphoneDevice = microphones.first { $0.uniqueID.hasPrefix(Self.microphoneIDPrefix) }
        cameraConnected = cameraDevice != nil
        microphoneConnected = microphoneDevice != nil
        cameraName = cameraDevice?.localizedName ?? "未连接"
        microphoneName = microphoneDevice?.localizedName ?? "未连接"
        cameraPermissionGranted = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        microphonePermissionGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized

        var reconfigure = false
        if oldCameraID != cameraDevice?.uniqueID {
            invalidatePendingAccessRequests()
            wantsCamera = false
            cameraRunning = false
            reconfigure = true
        }
        if oldMicrophoneID != microphoneDevice?.uniqueID {
            invalidatePendingAccessRequests()
            wantsMicrophone = false
            microphoneRunning = false
            microphoneLevel = 0
            reconfigure = true
        }
        if reconfigure { updateCaptureSession() }
    }

    func toggleCamera() {
        if wantsCamera {
            invalidatePendingAccessRequests()
            wantsCamera = false
            cameraRunning = false
            lastError = nil
            updateCaptureSession()
            return
        }
        refresh()
        guard cameraDevice != nil else {
            lastError = "未找到 TNT go 摄像头。请检查 USB-C 视频线连接。"
            return
        }
        invalidatePendingAccessRequests()
        let generation = captureGeneration
        requestAccess(for: .video) { [weak self] granted in
            guard let self, self.captureGeneration == generation else { return }
            self.cameraPermissionGranted = granted
            guard granted else {
                self.lastError = "没有摄像头权限。请允许 TNT go 使用摄像头后重试。"
                return
            }
            self.wantsCamera = true
            self.lastError = nil
            self.updateCaptureSession()
        }
    }

    func toggleMicrophone() {
        if wantsMicrophone {
            invalidatePendingAccessRequests()
            wantsMicrophone = false
            microphoneRunning = false
            microphoneLevel = 0
            lastError = nil
            updateCaptureSession()
            return
        }
        refresh()
        guard microphoneDevice != nil else {
            lastError = "未找到 TNT go 麦克风。请检查 USB-C 视频线连接。"
            return
        }
        invalidatePendingAccessRequests()
        let generation = captureGeneration
        requestAccess(for: .audio) { [weak self] granted in
            guard let self, self.captureGeneration == generation else { return }
            self.microphonePermissionGranted = granted
            guard granted else {
                self.lastError = "没有麦克风权限。请允许 TNT go 使用麦克风后重试。"
                return
            }
            self.wantsMicrophone = true
            self.lastError = nil
            self.updateCaptureSession()
        }
    }

    func stopCapture() {
        invalidatePendingAccessRequests()
        wantsCamera = false
        wantsMicrophone = false
        cameraRunning = false
        microphoneRunning = false
        microphoneLevel = 0
        updateCaptureSession()
    }

    func shutdown() {
        invalidatePendingAccessRequests()
        wantsCamera = false
        wantsMicrophone = false
        pipeline.shutdown()
    }

    func openCameraSettings() {
        permissions.openSettings(anchor: "Privacy_Camera")
    }

    func openMicrophoneSettings() {
        permissions.openSettings(anchor: "Privacy_Microphone")
    }

    private func requestAccess(for mediaType: AVMediaType, completion: @escaping @MainActor (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: mediaType) {
        case .authorized:
            completion(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: mediaType) { granted in
                Task { @MainActor in completion(granted) }
            }
        case .denied, .restricted:
            completion(false)
        @unknown default:
            completion(false)
        }
    }

    private func updateCaptureSession() {
        let enableCamera = wantsCamera
        let enableMicrophone = wantsMicrophone
        let camera = cameraDevice
        let microphone = microphoneDevice
        pipeline.configure(
            camera: camera,
            microphone: microphone,
            enableCamera: enableCamera,
            enableMicrophone: enableMicrophone
        ) { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                if result.cameraError != nil { self.wantsCamera = false }
                if result.microphoneError != nil { self.wantsMicrophone = false }
                self.cameraRunning = self.wantsCamera && result.cameraRunning
                self.microphoneRunning = self.wantsMicrophone && result.microphoneRunning
                if !self.microphoneRunning { self.microphoneLevel = 0 }
                if let error = result.cameraError ?? result.microphoneError {
                    self.lastError = error
                }
            }
        }
    }

    private func observeDevices() {
        let center = NotificationCenter.default
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
            observers.append(observer)
        }
        let runtimeError = center.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: captureSession,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor in
                guard let self else { return }
                self.invalidatePendingAccessRequests()
                let error = notification.userInfo?[AVCaptureSessionErrorKey] as? NSError
                self.wantsCamera = false
                self.wantsMicrophone = false
                self.cameraRunning = false
                self.microphoneRunning = false
                self.microphoneLevel = 0
                self.lastError = "音视频采集已中断：\(error?.localizedDescription ?? "未知错误")"
                self.updateCaptureSession()
            }
        }
        observers.append(runtimeError)
    }
}

