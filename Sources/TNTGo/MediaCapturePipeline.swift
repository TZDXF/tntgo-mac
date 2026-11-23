@preconcurrency import AVFoundation
import AudioToolbox
import CoreMedia
import Foundation

struct MediaCaptureResult {
    let running: Bool
    let cameraError: String?
    let microphoneError: String?
}

/// Owns all mutable AVCapture state. Configuration and sample delivery use separate serial queues.
final class MediaCapturePipeline: NSObject {
    let session = AVCaptureSession()
    var onLevel: (Float) -> Void = { _ in }

    private let captureQueue = DispatchQueue(label: "dev.tntgo.mac.media.capture")
    private let audioQueue = DispatchQueue(label: "dev.tntgo.mac.media.audio")
    private var cameraInput: AVCaptureDeviceInput?
    private var microphoneInput: AVCaptureDeviceInput?
    private var audioOutput: AVCaptureAudioDataOutput?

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

            self.session.beginConfiguration()
            if self.session.canSetSessionPreset(.high) {
                self.session.sessionPreset = .high
            }

            if enableCamera {
                if self.cameraInput == nil {
                    if let requestedCamera {
                        do {
                            let input = try AVCaptureDeviceInput(device: requestedCamera)
                            if self.session.canAddInput(input) {
                                self.session.addInput(input)
                                self.cameraInput = input
                            } else {
                                cameraError = "无法把 TNT go 摄像头加入采集会话。"
                            }
                        } catch {
                            cameraError = "摄像头打开失败：\(error.localizedDescription)"
                        }
                    } else {
                        cameraError = "TNT go 摄像头已断开。"
                    }
                }
            } else if let cameraInput = self.cameraInput {
                self.session.removeInput(cameraInput)
                self.cameraInput = nil
            }

            if enableMicrophone {
                if self.microphoneInput == nil {
                    if let requestedMicrophone {
                        do {
                            let input = try AVCaptureDeviceInput(device: requestedMicrophone)
                            if self.session.canAddInput(input) {
                                self.session.addInput(input)
                                self.microphoneInput = input
                            } else {
                                microphoneError = "无法把 TNT go 麦克风加入采集会话。"
                            }
                        } catch {
                            microphoneError = "麦克风打开失败：\(error.localizedDescription)"
                        }
                    } else {
                        microphoneError = "TNT go 麦克风已断开。"
                    }
                }
                if self.microphoneInput != nil && self.audioOutput == nil {
                    let output = AVCaptureAudioDataOutput()
                    output.setSampleBufferDelegate(self, queue: self.audioQueue)
                    if self.session.canAddOutput(output) {
                        self.session.addOutput(output)
                        self.audioOutput = output
                    } else {
                        output.setSampleBufferDelegate(nil, queue: nil)
                        microphoneError = "无法启用麦克风电平检测。"
                    }
                }
            } else {
                if let audioOutput = self.audioOutput {
                    self.session.removeOutput(audioOutput)
                    audioOutput.setSampleBufferDelegate(nil, queue: nil)
                    self.audioOutput = nil
                }
                if let microphoneInput = self.microphoneInput {
                    self.session.removeInput(microphoneInput)
                    self.microphoneInput = nil
                }
            }
            self.session.commitConfiguration()

            let shouldRun = (enableCamera && cameraError == nil) || (enableMicrophone && microphoneError == nil)
            if shouldRun && !self.session.isRunning {
                self.session.startRunning()
            } else if !shouldRun && self.session.isRunning {
                self.session.stopRunning()
            }
            completion(MediaCaptureResult(
                running: self.session.isRunning,
                cameraError: cameraError,
                microphoneError: microphoneError
            ))
        }
    }

    func shutdown() {
        captureQueue.sync {
            if session.isRunning {
                session.stopRunning()
            }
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
