import AVFoundation
import Observation
import UIKit

@MainActor
@Observable
final class RecorderModel {
    enum Phase: Equatable {
        case preparing
        case denied(title: String)
        case unavailable(String)
        case ready
        case countdown(Int)
        case recording(since: Date?)
        case finishing
    }

    private(set) var phase = Phase.preparing
    private(set) var isInterrupted = false
    /// False when the face filter is on but the camera sees no face.
    private(set) var hasFace = true
    private(set) var device: AVCaptureDevice?
    /// How far the frames with a drawn background are already turned.
    private(set) var frameAngle: CGFloat = 90
    private(set) var take: Take?
    var errorMessage: String?
    var scroll = PrompterScroll()
    /// The script on screen, for the scroll zones.
    @ObservationIgnored weak var prompter: PrompterTextView.Coordinator?

    let words: Int
    @ObservationIgnored private var engine: CaptureEngine!
    @ObservationIgnored private var countdown: Task<Void, Never>?
    @ObservationIgnored private var rotationObservation: NSKeyValueObservation?
    @ObservationIgnored private var captureRotation: AVCaptureDevice.RotationCoordinator?

    init(script: String) {
        words = ReadingTime.wordCount(script)
        engine = CaptureEngine { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
    }

    var session: AVCaptureSession { engine.session }

    var isRecording: Bool { if case .recording = phase { true } else { false } }

    /// True from the tap on Record until the video file is complete.
    var isBusy: Bool {
        switch phase {
        case .countdown, .recording, .finishing: true
        default: false
        }
    }

    // MARK: Camera

    func prepare(front: Bool, look: Look?) async {
        #if targetEnvironment(simulator)
        phase = .ready
        #else
        let camera = await AVCaptureDevice.requestAccess(for: .video)
        let microphone = await AVCaptureDevice.requestAccess(for: .audio)
        guard camera, microphone else {
            phase = .denied(title: camera ? "Microphone is off" : microphone ? "Camera is off" : "Camera and microphone are off")
            return
        }
        do {
            let device = try await engine.run(front: front, look: look)
            self.device = device
            follow(device)
            if !isBusy { phase = .ready }
        } catch {
            phase = .unavailable(error.localizedDescription)
        }
        #endif
    }

    func setLook(_ look: Look) { engine.setLook(look) }

    func showComposedPicture(on renderer: AVSampleBufferVideoRenderer) { engine.showComposedPicture(on: renderer) }

    private func follow(_ device: AVCaptureDevice) {
        guard captureRotation?.device !== device else { return }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        captureRotation = coordinator
        rotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]) { [weak self] _, change in
            guard let angle = change.newValue else { return }
            Task { @MainActor in
                guard let self, !self.isBusy else { return }
                self.frameAngle = angle
                self.engine.setFrameAngle(angle)
            }
        }
    }

    func close() {
        countdown?.cancel()
        silenceCallAlerts(false)
        engine.stop()
        isInterrupted = false
        AppDelegate.lockOrientation(false)
        UIApplication.shared.isIdleTimerDisabled = false
    }

    // MARK: Recording

    func record() {
        guard phase == .ready, !isInterrupted else { return }
        scroll.reset()
        silenceCallAlerts(true)
        UIApplication.shared.isIdleTimerDisabled = true
        AppDelegate.lockOrientation(true)
        countdown = Task {
            for number in [3, 2, 1] {
                phase = .countdown(number)
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            startRecording()
        }
    }

    func stop() {
        switch phase {
        case .countdown:
            countdown?.cancel()
            backToReady()
        case .recording:
            phase = .finishing
            scroll.pause(at: .now)
            #if targetEnvironment(simulator)
            Task {
                do { handle(.finished(try await SimulatedCamera.makeClip(), storageFull: false)) }
                catch { handle(.failed("The simulated clip couldn’t be made.")) }
            }
            #else
            engine.stopRecording()
            #endif
        default: break
        }
    }

    func toggleScroll() {
        scroll.isRunning ? scroll.pause(at: .now) : scroll.start(at: .now)
    }

    func discardTake() {
        take?.delete()
        take = nil
        scroll.reset()
        phase = .preparing
    }

    private func startRecording() {
        guard !isInterrupted else { return backToReady() }
        phase = .recording(since: nil)
        #if targetEnvironment(simulator)
        handle(.started)
        #else
        do {
            engine.startRecording(to: try Take.newURL(),
                                  rotationAngle: captureRotation?.videoRotationAngleForHorizonLevelCapture ?? 90)
        } catch {
            handle(.failed("There’s no space to save a video. Free up storage and try again."))
        }
        #endif
    }

    /// Asks iOS not to let an incoming call's alert cut a take short; answering it still does.
    /// Apps can't block other notifications. That takes a Focus, which only the owner can turn on.
    private func silenceCallAlerts(_ isOn: Bool) {
        try? AVAudioSession.sharedInstance().setPrefersNoInterruptionsFromSystemAlerts(isOn)
    }

    private func backToReady() {
        scroll.reset()
        silenceCallAlerts(false)
        phase = .ready
        AppDelegate.lockOrientation(false)
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func handle(_ event: CaptureEvent) {
        switch event {
        case .started:
            guard isRecording else { return }
            phase = .recording(since: .now)
            scroll.start(at: .now)
        case let .finished(url, storageFull):
            // Also reached without a tap on Stop, after an interruption or when storage is full.
            phase = .finishing
            scroll.pause(at: .now)
            Task {
                // The original recording is kept when the sound can't be improved.
                await Task.detached { try? await VoiceCleaner.clean(url) }.value
                backToReady()
                take = Take(url: url, note: storageFull ? "Recording stopped because storage is full." : nil)
            }
        case let .failed(message):
            engine.stopRecording()
            backToReady()
            errorMessage = message
        case .interrupted:
            isInterrupted = true
            if case .countdown = phase { stop() }
        case .resumed:
            isInterrupted = false
        case let .faceFound(found):
            hasFace = found
        }
    }
}
