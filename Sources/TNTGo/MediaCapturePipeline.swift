@preconcurrency import AVFoundation
import AudioToolbox
import CoreMedia
import Foundation

struct MediaCaptureResult {
    let cameraRunning: Bool
    let microphoneRunning: Bool
    let cameraError: String?
    let microphoneError: String?
}

/// Owns all mutable AVCapture state. Configuration and sample delivery use separate serial queues.
final class MediaCapturePipeline: NSObject {
    let cameraSession = AVCaptureSession()
    private let microphoneSession = AVCaptureSession()
    var onLevel: (Float) -> Void = { _ in }

    private let captureQueue = DispatchQueue(label: "dev.tntgo.mac.media.capture")
    private let audioQueue = DispatchQueue(label: "dev.tntgo.mac.media.audio")

    func configure(
        camera requestedCamera: AVCaptureDevice?,
        microphone requestedMicrophone: AVCaptureDevice?,
        enableCamera: Bool,
        enableMicrophone: Bool,
        completion: @escaping (MediaCaptureResult) -> Void
    ) {
        captureQueue.async {
            var cameraError: String?
            var microphoneError: String?
            let cameraReady = self.configureCamera(
                requestedCamera,
                enabled: enableCamera,
                error: &cameraError
            )
            let microphoneReady = self.configureMicrophone(
                requestedMicrophone,
                enabled: enableMicrophone,
                error: &microphoneError
            )
            self.updateRunningState(self.cameraSession, shouldRun: cameraReady)
            self.updateRunningState(self.microphoneSession, shouldRun: microphoneReady)
            completion(MediaCaptureResult(
                cameraRunning: self.cameraSession.isRunning,
                microphoneRunning: self.microphoneSession.isRunning,
                cameraError: cameraError,
                microphoneError: microphoneError
            ))
        }
    }

    func shutdown() {
        captureQueue.sync {
            if cameraSession.isRunning { cameraSession.stopRunning() }
            if microphoneSession.isRunning { microphoneSession.stopRunning() }
        }
    }

    private func configureCamera(
        _ device: AVCaptureDevice?,
        enabled: Bool,
        error: inout String?
    ) -> Bool {
        cameraSession.beginConfiguration()
        if cameraSession.canSetSessionPreset(.hd1280x720) {
            cameraSession.sessionPreset = .hd1280x720
        } else if cameraSession.canSetSessionPreset(.medium) {
            cameraSession.sessionPreset = .medium
        }
        let currentInput = cameraSession.inputs.compactMap { $0 as? AVCaptureDeviceInput }.first
        if currentInput?.device.uniqueID == device?.uniqueID,
           currentInput != nil,
           (!enabled || device != nil) {
            cameraSession.commitConfiguration()
            return enabled
        }
        for input in cameraSession.inputs { cameraSession.removeInput(input) }
        if enabled {
            if let device {
                do {
                    let input = try AVCaptureDeviceInput(device: device)
                    if cameraSession.canAddInput(input) {
                        cameraSession.addInput(input)
                    } else {
                        error = "无法把 TNT go 摄像头加入采集会话。"
                    }
                } catch let captureError {
                    error = "摄像头打开失败：\(captureError.localizedDescription)"
                }
            } else {
                error = "TNT go 摄像头已断开。"
            }
        }
        cameraSession.commitConfiguration()
        return enabled && cameraSession.inputs.contains {
            ($0 as? AVCaptureDeviceInput)?.device.uniqueID == device?.uniqueID
        }
    }

    private func configureMicrophone(
        _ device: AVCaptureDevice?,
        enabled: Bool,
        error: inout String?
    ) -> Bool {
        microphoneSession.beginConfiguration()
        let currentInput = microphoneSession.inputs.compactMap { $0 as? AVCaptureDeviceInput }.first
        let hasAudioOutput = microphoneSession.outputs.contains { $0 is AVCaptureAudioDataOutput }
        if currentInput?.device.uniqueID == device?.uniqueID,
           currentInput != nil,
           hasAudioOutput,
           (!enabled || device != nil) {
            microphoneSession.commitConfiguration()
            return enabled
        }
        for output in microphoneSession.outputs {
            if let audioOutput = output as? AVCaptureAudioDataOutput {
                audioOutput.setSampleBufferDelegate(nil, queue: nil)
            }
            microphoneSession.removeOutput(output)
        }
        for input in microphoneSession.inputs { microphoneSession.removeInput(input) }
        if enabled {
            if let device {
                do {
                    let input = try AVCaptureDeviceInput(device: device)
                    let output = AVCaptureAudioDataOutput()
                    output.audioSettings = [
                        AVFormatIDKey: kAudioFormatLinearPCM,
                        AVLinearPCMIsFloatKey: true,
                        AVLinearPCMBitDepthKey: 32,
                        AVLinearPCMIsNonInterleaved: false,
                        AVLinearPCMIsBigEndianKey: false,
                        AVSampleRateKey: 48_000,
                        AVNumberOfChannelsKey: 2
                    ]
                    output.setSampleBufferDelegate(self, queue: audioQueue)
                    if microphoneSession.canAddInput(input), microphoneSession.canAddOutput(output) {
                        microphoneSession.addInput(input)
                        microphoneSession.addOutput(output)
                    } else {
                        output.setSampleBufferDelegate(nil, queue: nil)
                        error = "无法启用 TNT go 麦克风电平检测。"
                    }
                } catch let captureError {
                    error = "麦克风打开失败：\(captureError.localizedDescription)"
                }
            } else {
                error = "TNT go 麦克风已断开。"
            }
        }
        microphoneSession.commitConfiguration()
        return enabled && microphoneSession.inputs.contains {
            ($0 as? AVCaptureDeviceInput)?.device.uniqueID == device?.uniqueID
        } && microphoneSession.outputs.contains { $0 is AVCaptureAudioDataOutput }
    }

    private func updateRunningState(_ session: AVCaptureSession, shouldRun: Bool) {
        if shouldRun && !session.isRunning {
            session.startRunning()
        } else if !shouldRun && session.isRunning {
            session.stopRunning()
        }
    }
}

extension MediaCapturePipeline: AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let level = Self.microphoneLevel(from: sampleBuffer) else { return }
        onLevel(level)
    }

    private static func microphoneLevel(from sampleBuffer: CMSampleBuffer) -> Float? {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let description = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription) else { return nil }
        let format = description.pointee
        let bytesPerSample = Int(format.mBitsPerChannel / 8)
        guard bytesPerSample > 0 else { return nil }

        let channelCount = max(Int(format.mChannelsPerFrame), 1)
        let isNonInterleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let bufferCount = isNonInterleaved ? channelCount : 1
        let listSize = MemoryLayout<AudioBufferList>.size + max(0, bufferCount - 1) * MemoryLayout<AudioBuffer>.size
        let rawList = UnsafeMutableRawPointer.allocate(byteCount: listSize, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawList.deallocate() }
        let audioList = rawList.bindMemory(to: AudioBufferList.self, capacity: 1)
        var retainedBlockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: audioList,
            bufferListSize: listSize,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: 0,
            blockBufferOut: &retainedBlockBuffer
        )
        guard status == noErr else { return nil }

        var squareSum = 0.0
        var sampleCount = 0
        for buffer in UnsafeMutableAudioBufferListPointer(audioList) {
            guard let data = buffer.mData else { continue }
            let count = Int(buffer.mDataByteSize) / bytesPerSample
            if format.mFormatFlags & kAudioFormatFlagIsFloat != 0 {
                if bytesPerSample == MemoryLayout<Float>.size {
                    let samples = data.bindMemory(to: Float.self, capacity: count)
                    for index in 0..<count {
                        let value = Double(samples[index])
                        squareSum += value * value
                    }
                    sampleCount += count
                }
            } else if bytesPerSample == MemoryLayout<Int16>.size {
                let samples = data.bindMemory(to: Int16.self, capacity: count)
                for index in 0..<count {
                    let value = Double(samples[index]) / Double(Int16.max)
                    squareSum += value * value
                }
                sampleCount += count
            } else if bytesPerSample == MemoryLayout<Int32>.size {
                let samples = data.bindMemory(to: Int32.self, capacity: count)
                for index in 0..<count {
                    let value = Double(samples[index]) / Double(Int32.max)
                    squareSum += value * value
                }
                sampleCount += count
            }
        }
        guard sampleCount > 0 else { return nil }
        let rms = sqrt(squareSum / Double(sampleCount))
        let decibels = 20 * log10(max(rms, 0.000001))
        return Float(min(1, max(0, (decibels + 60) / 60)))
    }
}
