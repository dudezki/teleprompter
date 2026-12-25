import AVFoundation

/// Owns the capture session. Every session change happens on one serial queue,
/// which is what makes the unchecked Sendable conformance safe.
final class CaptureEngine: NSObject, @unchecked Sendable {
    enum Failure: LocalizedError {
        case noCamera, noMicrophone, cannotConfigure

        var errorDescription: String? {
            switch self {
            case .noCamera: "No camera was found on this device."
            case .noMicrophone: "No microphone was found on this device."
            case .cannotConfigure: "The camera couldn’t start. Close other camera apps and try again."
            }
        }
    }

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "capture-session")
    private let movieOutput = AVCaptureMovieFileOutput()
    private let composer: ComposedRecorder
    private var videoInput: AVCaptureDeviceInput?
    private var wantsToRun = false
    private var hasMicrophone = false
    private var isComposing = false
    /// The look and the rotation are fixed while a take is being written.
    private var composerIsBusy = false
    private var frameAngle: CGFloat = 90
    private let send: @Sendable (CaptureEvent) -> Void

    init(send: @escaping @Sendable (CaptureEvent) -> Void) {
        self.send = send
        composer = ComposedRecorder(send: send)
        super.init()
        movieOutput.minFreeDiskSpaceLimit = 200_000_000
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(wasInterrupted), name: AVCaptureSession.wasInterruptedNotification, object: session)
        center.addObserver(self, selector: #selector(interruptionEnded), name: AVCaptureSession.interruptionEndedNotification, object: session)
        center.addObserver(self, selector: #selector(runtimeError), name: AVCaptureSession.runtimeErrorNotification, object: session)
    }

    /// Selects a camera and starts the preview. Without a look the camera's own picture is used.
    func run(front: Bool, look: Look?) async throws -> AVCaptureDevice {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result {
                    if let look { self.composer.setLook(look) }
                    let device = try self.configure(front: front, composes: look != nil)
                    self.wantsToRun = true
                    if !self.session.isRunning { self.session.startRunning() }
                    return device
                })
            }
        }
    }

    func stop() {
        queue.async {
            self.wantsToRun = false
            self.endRecording()
            self.session.stopRunning()
        }
    }

    func startRecording(to url: URL, rotationAngle: CGFloat) {
        queue.async {
            if self.session.isRunning, self.isComposing {
                self.composerIsBusy = true
                self.composer.start(to: url)
                return
            }
            guard self.session.isRunning, let connection = self.movieOutput.connection(with: .video) else {
                self.send(.failed("The camera isn’t ready. Try again."))
                return
            }
            if connection.isVideoRotationAngleSupported(rotationAngle) {
                connection.videoRotationAngle = rotationAngle
            }
            self.movieOutput.startRecording(to: url, recordingDelegate: self)
        }
    }

    func stopRecording() {
        queue.async { self.endRecording() }
    }

    private func endRecording() {
        if movieOutput.isRecording { movieOutput.stopRecording() }
        if composerIsBusy {
            composerIsBusy = false
            composer.finish()
        }
    }

    func setLook(_ look: Look) {
        queue.async { if !self.composerIsBusy { self.composer.setLook(look) } }
    }

    func showComposedPicture(on renderer: AVSampleBufferVideoRenderer) { composer.show(on: renderer) }

    /// The composed picture has to arrive upright, because the person is found in it.
    func setFrameAngle(_ angle: CGFloat) {
        queue.async {
            guard !self.composerIsBusy else { return }
            self.frameAngle = angle
            self.applyFrameAngle()
        }
    }

    private func applyFrameAngle() {
        guard let connection = composer.video.connection(with: .video), connection.videoRotationAngle != frameAngle,
              connection.isVideoRotationAngleSupported(frameAngle) else { return }
        connection.videoRotationAngle = frameAngle
    }

    private func configure(front: Bool, composes: Bool) throws -> AVCaptureDevice {
        let position: AVCaptureDevice.Position = front ? .front : .back
        if let current = videoInput?.device, current.position == position, isComposing == composes { return current }
        guard let device = Self.camera(at: position) else { throw Failure.noCamera }
        let input = try AVCaptureDeviceInput(device: device)

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        if !hasMicrophone {
            guard let microphone = AVCaptureDevice.default(for: .audio) else { throw Failure.noMicrophone }
            let audio = try AVCaptureDeviceInput(device: microphone)
            guard session.canAddInput(audio) else { throw Failure.cannotConfigure }
            session.addInput(audio)
            hasMicrophone = true
        }

        // Anything that fails below leaves no camera, so the next attempt starts clean.
        if let videoInput { session.removeInput(videoInput) }
        videoInput = nil
        for output in session.outputs { session.removeOutput(output) }

        session.sessionPreset = .high
        guard session.canAddInput(input) else { throw Failure.cannotConfigure }
        session.addInput(input)
        if session.canSetSessionPreset(.hd1920x1080) { session.sessionPreset = .hd1920x1080 }
        let outputs: [AVCaptureOutput] = composes ? [composer.video, composer.audio] : [movieOutput]
        for output in outputs {
            guard session.canAddOutput(output) else { throw Failure.cannotConfigure }
            session.addOutput(output)
        }
        videoInput = input
        isComposing = composes
        applyFrameAngle()
        return device
    }

    private static func camera(at position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        [.builtInWideAngleCamera, .builtInTrueDepthCamera, .builtInUltraWideCamera].lazy
            .compactMap { AVCaptureDevice.default($0, for: .video, position: position) }.first
    }

    @objc private func wasInterrupted() {
        send(.interrupted)
        // The movie output ends its own recording; the composed one has to be told.
        queue.async { if self.composerIsBusy { self.endRecording() } }
    }
    @objc private func interruptionEnded() { send(.resumed) }

    @objc private func runtimeError() {
        queue.async {
            guard self.wantsToRun, !self.session.isRunning else { return }
            self.session.startRunning()
            self.send(self.session.isRunning ? .resumed : .interrupted)
        }
    }
}

extension CaptureEngine: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL,
                    from connections: [AVCaptureConnection]) {
        send(.started)
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo url: URL,
                    from connections: [AVCaptureConnection], error: (any Error)?) {
        guard let error = error as NSError? else {
            send(.finished(url, storageFull: false))
            return
        }
        // A call or full storage ends the recording early, but the file is still good.
        let isPlayable = error.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? false
        if isPlayable {
            send(.finished(url, storageFull: error.code == AVError.diskFull.rawValue))
        } else {
            try? FileManager.default.removeItem(at: url)
            send(.failed(error.code == AVError.diskFull.rawValue
                ? "Your iPhone is out of storage. Free up space and try again."
                : "The recording stopped and couldn’t be kept. Try again."))
        }
    }
}
