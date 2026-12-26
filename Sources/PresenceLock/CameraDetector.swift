import AVFoundation
import CoreMediaIO
import Foundation
import Vision

/// Outcome of a single on-device built-in camera presence check.
enum PresenceCheckResult {
    case present(String)
    case absent
    case skipped(String)
    case unauthorized
}

/// Captures a brief burst of frames strictly from the built-in Mac camera (never Continuity
/// Cameras on iPhones) and runs Apple Vision face + upper-body detection entirely in memory.
/// Frames are never written to disk or transmitted over the network.
final class CameraPresenceDetector: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let captureQueue = DispatchQueue(label: "io.github.lellansin.presence-lock.camera")
    private var isChecking = false

    private var frameCount = 0
    private var detectedDetail: String?
    private var semaphore: DispatchSemaphore?
    private var activeSession: AVCaptureSession?

    // Discard initial frames while auto-exposure settles, then inspect up to 3 frames.
    private let warmupFrames = 5
    private let maxAnalyzedFrames = 3

    static func findBuiltInCamera() -> AVCaptureDevice? {
        let front = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera],
            mediaType: .video,
            position: .front
        )
        if let device = front.devices.first {
            return device
        }
        let fallback = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera],
            mediaType: .video,
            position: .unspecified
        )
        return fallback.devices.first
    }

    /// Checks CoreMediaIO to detect if another app (e.g. video call) is currently using any camera.
    static func isCameraRunningSomewhere() -> Bool {
        var propAddress = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var dataSize: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(
            CMIOObjectID(kCMIOObjectSystemObject),
            &propAddress,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return false
        }

        let count = Int(dataSize) / MemoryLayout<CMIODeviceID>.size
        var devices = [CMIODeviceID](repeating: 0, count: count)
        var dataUsed: UInt32 = 0
        guard CMIOObjectGetPropertyData(
            CMIOObjectID(kCMIOObjectSystemObject),
            &propAddress,
            0,
            nil,
            dataSize,
            &dataUsed,
            &devices
        ) == noErr else {
            return false
        }

        for deviceID in devices {
            var runAddr = CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
            )
            var isRunning: UInt32 = 0
            var runUsed: UInt32 = 0
            let status = CMIOObjectGetPropertyData(
                deviceID,
                &runAddr,
                0,
                nil,
                UInt32(MemoryLayout<UInt32>.size),
                &runUsed,
                &isRunning
            )
            if status == noErr && isRunning != 0 {
                return true
            }
        }
        return false
    }

    func checkPresence(completion: @escaping (PresenceCheckResult) -> Void) {
        captureQueue.async { [weak self] in
            guard let self else { return }
            if self.isChecking {
                completion(.skipped("check already in progress"))
                return
            }

            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
                completion(.unauthorized)
                return
            }

            // Avoid interfering with video calls and treat active camera usage as present
            if Self.isCameraRunningSomewhere() {
                completion(.present("camera in use by another app"))
                return
            }

            guard let device = Self.findBuiltInCamera() else {
                completion(.skipped("no built-in camera found"))
                return
            }
            if device.isInUseByAnotherApplication {
                completion(.present("built-in camera in use"))
                return
            }

            self.isChecking = true
            self.frameCount = 0
            self.detectedDetail = nil
            let sem = DispatchSemaphore(value: 0)
            self.semaphore = sem

            let session = AVCaptureSession()
            session.sessionPreset = .medium
            do {
                let input = try AVCaptureDeviceInput(device: device)
                guard session.canAddInput(input) else {
                    self.isChecking = false
                    completion(.skipped("unable to attach camera input"))
                    return
                }
                session.addInput(input)
            } catch {
                self.isChecking = false
                completion(.skipped("camera input error: \(error.localizedDescription)"))
                return
            }

            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ]
            output.setSampleBufferDelegate(self, queue: self.captureQueue)
            guard session.canAddOutput(output) else {
                self.isChecking = false
                completion(.skipped("unable to attach camera output"))
                return
            }
            session.addOutput(output)

            self.activeSession = session
            session.startRunning()

            // Wait off captureQueue so delegate callbacks can execute concurrently
            DispatchQueue.global(qos: .utility).async { [weak self] in
                _ = sem.wait(timeout: .now() + 2.2)
                self?.captureQueue.async {
                    guard let self else { return }
                    session.stopRunning()
                    self.activeSession = nil
                    self.semaphore = nil
                    let detail = self.detectedDetail
                    let frames = self.frameCount
                    self.isChecking = false
                    if let detail {
                        completion(.present(detail))
                    } else if frames == 0 {
                        completion(.skipped("no frames captured (lid may be closed)"))
                    } else {
                        completion(.absent)
                    }
                }
            }
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard isChecking, detectedDetail == nil else { return }
        frameCount += 1
        if frameCount <= warmupFrames {
            return
        }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        if let reason = detectPerson(in: pixelBuffer) {
            detectedDetail = reason
            semaphore?.signal()
            return
        }

        if frameCount >= warmupFrames + maxAnalyzedFrames {
            semaphore?.signal()
        }
    }

    private func detectPerson(in pixelBuffer: CVPixelBuffer) -> String? {
        let faceRequest = VNDetectFaceRectanglesRequest()
        let humanRequest = VNDetectHumanRectanglesRequest()
        humanRequest.upperBodyOnly = true

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        do {
            try handler.perform([faceRequest, humanRequest])
        } catch {
            return nil
        }

        if let faces = faceRequest.results, !faces.isEmpty {
            let best = faces.map(\.confidence).max() ?? 0
            if best >= 0.45 {
                return String(format: "face %.2f", best)
            }
        }
        if let humans = humanRequest.results, !humans.isEmpty {
            let best = humans.map(\.confidence).max() ?? 0
            if best >= 0.50 {
                return String(format: "person %.2f", best)
            }
        }
        return nil
    }
}
