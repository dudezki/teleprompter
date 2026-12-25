import AVFoundation
import SwiftUI

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let device: AVCaptureDevice?

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) { view.follow(device) }

    final class PreviewView: UIView {
        override static var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        private var rotation: AVCaptureDevice.RotationCoordinator?
        private var observation: NSKeyValueObservation?

        /// Keeps the preview upright as the phone turns.
        func follow(_ device: AVCaptureDevice?) {
            guard let device, rotation?.device !== device else { return }
            let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
            rotation = coordinator
            observation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] _, change in
                guard let angle = change.newValue else { return }
                Task { @MainActor in self?.rotate(to: angle) }
            }
        }

        private func rotate(to angle: CGFloat) {
            guard let connection = previewLayer.connection, connection.isVideoRotationAngleSupported(angle) else { return }
            connection.videoRotationAngle = angle
        }
    }
}

/// Shows the camera picture with the chosen background already drawn in.
struct ComposedPreview: UIViewRepresentable {
    let model: RecorderModel
    let device: AVCaptureDevice?
    let frameAngle: CGFloat

    func makeUIView(context: Context) -> PictureView {
        let view = PictureView()
        model.showComposedPicture(on: view.picture.sampleBufferRenderer)
        return view
    }

    func updateUIView(_ view: PictureView, context: Context) {
        view.follow(device)
        view.frameAngle = frameAngle
    }

    final class PictureView: UIView {
        let picture = AVSampleBufferDisplayLayer()
        var frameAngle: CGFloat = 90 { didSet { if frameAngle != oldValue { setNeedsLayout() } } }
        private var screenAngle: CGFloat = 90 { didSet { if screenAngle != oldValue { setNeedsLayout() } } }
        private var rotation: AVCaptureDevice.RotationCoordinator?
        private var observation: NSKeyValueObservation?

        override init(frame: CGRect) {
            super.init(frame: frame)
            clipsToBounds = true
            picture.videoGravity = .resizeAspectFill
            layer.addSublayer(picture)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        func follow(_ device: AVCaptureDevice?) {
            guard let device, rotation?.device !== device else { return }
            let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: picture)
            rotation = coordinator
            observation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] _, change in
                guard let angle = change.newValue else { return }
                Task { @MainActor in self?.screenAngle = angle }
            }
            setNeedsLayout()
        }

        /// Frames are upright for the phone, which differs from the screen when rotation is locked.
        /// The front camera is shown as a mirror; the recording is not mirrored.
        override func layoutSubviews() {
            super.layoutSubviews()
            let turn = screenAngle - frameAngle
            let isSideways = Int(turn.rounded()) % 180 != 0
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            picture.bounds.size = isSideways ? CGSize(width: bounds.height, height: bounds.width) : bounds.size
            picture.position = CGPoint(x: bounds.midX, y: bounds.midY)
            let mirror = CGAffineTransform(scaleX: rotation?.device?.position == .front ? -1 : 1, y: 1)
            picture.setAffineTransform(CGAffineTransform(rotationAngle: turn * .pi / 180).concatenating(mirror))
            CATransaction.commit()
        }
    }
}

/// Reports which side the front camera is on when the phone is sideways.
struct LensSideReader: UIViewRepresentable {
    @Binding var lensIsTrailing: Bool

    func makeUIView(context: Context) -> Reader { Reader() }

    func updateUIView(_ view: Reader, context: Context) {
        view.report = { if lensIsTrailing != $0 { lensIsTrailing = $0 } }
    }

    final class Reader: UIView {
        var report: ((Bool) -> Void)?

        override func layoutSubviews() {
            super.layoutSubviews()
            Task { [weak self] in
                guard let self, let scene = window?.windowScene else { return }
                report?(scene.effectiveGeometry.interfaceOrientation == .landscapeLeft)
            }
        }
    }
}
