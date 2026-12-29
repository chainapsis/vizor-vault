import AVFoundation
import ScreenCaptureKit

/// One source per scan or menu selection. The owner lives on the main queue.
/// The serial sample queue bounds Vision work and never writes video to disk.
final class VideoSource: NSObject, SCContentSharingPickerObserver, SCStreamDelegate,
    SCStreamOutput, AVCaptureVideoDataOutputSampleBufferDelegate {
    enum Failure { case cancelled, permission, unavailable }
    let input: CameraInput
    private let onFrame: (CVPixelBuffer, Data?) -> Void
    private let onFailure: (Failure) -> Void
    private let frames = DispatchQueue(label: "vault.capture.frames", qos: .userInitiated)
    private let setup = DispatchQueue(label: "vault.capture.setup", qos: .userInitiated)
    private let processing = DispatchSemaphore(value: 1)
    private var picking = false
    private var stream: SCStream?
    private var starting = false
    private var stopAfterStart: ((Bool) -> Void)?
    private var camera: AVCaptureSession?
    private var errors: NSObjectProtocol?
    private var stopped = false

    init(_ input: CameraInput, frame: @escaping (CVPixelBuffer, Data?) -> Void,
         failure: @escaping (Failure) -> Void) {
        self.input = input
        self.onFrame = frame
        self.onFailure = failure
    }

    static func permission(_ input: CameraInput, reply: @escaping (Bool) -> Void) {
        // The system picker grants access to a single window at start time.
        guard input == .webcam else { return reply(true) }
        AVCaptureDevice.requestAccess(for: .video) { allowed in
            DispatchQueue.main.async { reply(allowed) }
        }
    }

    func start() {
        if input == .webcam {
            if AVCaptureDevice.authorizationStatus(for: .video) == .authorized {
                return startCamera()
            }
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self, !self.stopped else { return }
                    if granted { self.startCamera() } else { self.onFailure(.permission) }
                }
            }
            return
        }
        // The OS, not an app-wide display recording, grants access to one
        // window. Never admit our own QR or recursively capture the preview.
        let picker = SCContentSharingPicker.shared
        var settings = SCContentSharingPickerConfiguration()
        settings.allowedPickerModes = [.singleWindow]
        settings.excludedBundleIDs = [Bundle.main.bundleIdentifier].compactMap { $0 }
        settings.allowsChangingSelectedContent = false
        picker.defaultConfiguration = settings
        picker.maximumStreamCount = 1
        picker.add(self)
        picking = true
        picker.isActive = true
        picker.present(using: .window)
    }

    private func detachPicker() {
        guard picking else { return }
        picking = false
        let picker = SCContentSharingPicker.shared
        picker.remove(self)
        picker.isActive = false
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker,
                              didCancelFor stream: SCStream?) {
        fail(.cancelled)
    }

    func contentSharingPickerStartDidFailWithError(_ error: Error) {
        fail(.permission)
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker,
                              didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopped, self.picking,
                  self.stream == nil, stream == nil else { return }
            guard filter.style == .window else { return self.onFailure(.permission) }
            let size = filter.contentRect.size
            let scale = min(CGFloat(filter.pointPixelScale), 2560 / max(size.width, size.height))
            guard size.width >= 1, size.height >= 1, scale.isFinite, scale > 0 else {
                return self.onFailure(.unavailable)
            }
            let config = SCStreamConfiguration()
            config.width = max(1, Int((size.width * scale).rounded()))
            config.height = max(1, Int((size.height * scale).rounded()))
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.showsCursor = false
            config.capturesAudio = false
            config.ignoreShadowsSingleWindow = true
            config.queueDepth = 3
            config.minimumFrameInterval = CMTime(value: 1, timescale: 20)
            let next = SCStream(filter: filter, configuration: config, delegate: self)
            do {
                try next.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.frames)
            } catch {
                return self.onFailure(.unavailable)
            }
            self.stream = next
            self.starting = true
            next.startCapture { error in
                DispatchQueue.main.async {
                    self.starting = false
                    // Cancelling the picker, switching sources or hiding the
                    // window can race a pending start. Never issue stop before
                    // start has settled or leave a late stream running.
                    if let finish = self.stopAfterStart {
                        self.stopAfterStart = nil
                        if error == nil {
                            next.stopCapture { finish($0 == nil) }
                        } else {
                            finish(true)
                        }
                    } else if !self.stopped, self.stream === next, error != nil {
                        self.stream = nil
                        self.onFailure(.permission)
                    }
                }
            }
        }
    }

    private func startCamera() {
        let session = AVCaptureSession()
        camera = session
        errors = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: .main
        ) { [weak self] _ in self?.fail(.unavailable) }
        setup.async { [self] in
            let builtIn = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified)
            guard let camera = builtIn ?? AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: camera),
                  session.canAddInput(input) else { return fail(.unavailable) }
            session.addInput(input)
            if session.canSetSessionPreset(.hd1920x1080) {
                session.sessionPreset = .hd1920x1080
            }
            let output = AVCaptureVideoDataOutput()
            output.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            ]
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: frames)
            guard session.canAddOutput(output) else { return fail(.unavailable) }
            session.addOutput(output)
            session.startRunning()
            if !session.isRunning { fail(.unavailable) }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopped, self.stream === stream else { return }
            self.stream = nil
            let cause = error as NSError
            let cancelled = cause.domain == SCStreamErrorDomain && cause.code == SCStreamError.userStopped.rawValue
            self.onFailure(cancelled ? .cancelled : .unavailable)
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let metadata = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let value = metadata.first?[.status] as? Int,
              SCFrameStatus(rawValue: value) == .complete else { return }
        receive(sample)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        receive(sampleBuffer)
    }

    private func receive(_ sample: CMSampleBuffer) {
        guard sample.isValid, let buffer = sample.imageBuffer,
              processing.wait(timeout: .now()) == .success else { return }
        let qr = autoreleasepool { try? BinaryQR.read(buffer) }
        DispatchQueue.main.async { [self] in
            defer { processing.signal() }
            guard !stopped else { return }
            onFrame(buffer, qr)
        }
    }

    private func fail(_ reason: Failure) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.onFailure(reason)
        }
    }

    /// Fence callbacks immediately. Complete only after capture and the
    /// outstanding sample queue have drained, before the native review opens.
    func stop(_ completion: @escaping (Bool) -> Void) {
        stopped = true
        detachPicker()
        if let errors { NotificationCenter.default.removeObserver(errors) }
        let drain: (Bool) -> Void = { [frames] success in
            frames.async { DispatchQueue.main.async { completion(success) } }
        }
        if let stream {
            self.stream = nil
            if starting {
                stopAfterStart = drain
            } else {
                stream.stopCapture { error in drain(error == nil) }
            }
        } else if let camera {
            self.camera = nil
            setup.async {
                camera.stopRunning()
                drain(!camera.isRunning)
            }
        } else {
            drain(true)
        }
    }
}
