import SwiftUI
import UIKit

/// An invisible area for the thumb. Resting a finger holds the script still, sliding moves it,
/// and lifting lets it carry on. VoiceOver skips it, because the pause button does the same job.
struct ScrollZone: UIViewRepresentable {
    let model: RecorderModel

    func makeUIView(context: Context) -> ScrollZoneView { ScrollZoneView(model: model) }
    func updateUIView(_ view: ScrollZoneView, context: Context) {}
}

/// Uses raw touches, so the script stops the moment the finger lands and is always let go,
/// even when the system cancels the touch.
final class ScrollZoneView: UIView {
    private let model: RecorderModel
    private weak var prompter: PrompterTextView.Coordinator?
    private var lastMove: TimeInterval = 0
    /// Points per second, upward.
    private var velocity: CGFloat = 0

    init(model: RecorderModel) {
        self.model = model
        super.init(frame: .zero)
        backgroundColor = .clear
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first, let prompter = model.prompter, prompter.hold() else { return }
        self.prompter = prompter
        lastMove = touch.timestamp
        velocity = 0
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first, let prompter else { return }
        let distance = touch.previousLocation(in: self).y - touch.location(in: self).y
        prompter.drag(by: distance)
        let elapsed = touch.timestamp - lastMove
        if elapsed > 0 { velocity = velocity * 0.4 + distance / elapsed * 0.6 }
        lastMove = touch.timestamp
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        // A finger that rested before lifting isn't a flick.
        let rested = (touches.first?.timestamp ?? 0) - lastMove > 0.08
        letGo(velocity: rested ? 0 : velocity)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { letGo(velocity: 0) }

    private func letGo(velocity: CGFloat) {
        prompter?.letGo(velocity: velocity)
        prompter = nil
    }
}
