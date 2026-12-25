import SwiftUI
import UIKit

/// Scrolls the script. A text view is used because it only draws the visible part,
/// so an hour-long script scrolls as smoothly as a short one.
struct PrompterTextView: UIViewRepresentable {
    let text: String
    let textSize: Double
    /// How far down the first line starts. A line moves up by its own height while it is spoken.
    let readingLine: CGFloat
    let isCentered: Bool
    let model: RecorderModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> PrompterUITextView {
        let view = PrompterUITextView(usingTextLayoutManager: false)
        view.backgroundColor = .clear
        view.isEditable = false
        view.isSelectable = false
        view.showsVerticalScrollIndicator = false
        view.contentInsetAdjustmentBehavior = .never
        view.layoutManager.allowsNonContiguousLayout = false
        view.textContainer.lineFragmentPadding = 0
        view.delegate = context.coordinator
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ view: PrompterUITextView, context: Context) {
        view.show(text, size: textSize, isCentered: isCentered)
        view.readingLine = readingLine
    }

    static func dismantleUIView(_ view: PrompterUITextView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        private let model: RecorderModel
        private weak var view: PrompterUITextView?
        private var link: CADisplayLink?
        private var resumesAfterDrag = false
        private var isTouching = false
        /// A finger is on a scroll zone.
        private var isHeld = false
        /// Speed left over from a flick on a scroll zone, in points per second.
        private var glide: CGFloat = 0

        init(model: RecorderModel) { self.model = model }

        func attach(to view: PrompterUITextView) {
            self.view = view
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
            model.prompter = self
        }

        func stop() { link?.invalidate() }

        // MARK: Scroll zones

        /// Stops the script under the finger. False when another finger already holds it.
        func hold() -> Bool {
            guard let view, !isHeld else { return false }
            beginDrag()
            isHeld = true
            // Ends any movement left from a flick on the text itself.
            view.setContentOffset(view.contentOffset, animated: false)
            return true
        }

        func drag(by distance: CGFloat) { view?.scroll(by: distance) }

        func letGo(velocity: CGFloat) {
            guard isHeld else { return }
            isHeld = false
            if abs(velocity) > 80 { glide = velocity } else { finishDrag() }
        }

        private func advanceGlide(by seconds: Double) {
            guard let view else { return }
            let hasRoom = view.scroll(by: glide * seconds)
            // Slows down like a normal iPhone scroll view.
            glide *= pow(UIScrollView.DecelerationRate.normal.rawValue, seconds * 1000)
            if !hasRoom || abs(glide) < 20 { finishDrag() }
        }

        @objc private func tick(_ link: CADisplayLink) {
            if glide != 0 { return advanceGlide(by: link.targetTimestamp - link.timestamp) }
            guard let view, !isTouching else { return }
            view.show(progress: model.scroll.progress(at: .now))
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { beginDrag() }

        private func beginDrag() {
            glide = 0
            if !isTouching { resumesAfterDrag = model.scroll.isRunning }
            isTouching = true
            model.scroll.pause(at: .now)
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { finishDrag() }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { finishDrag() }

        private func finishDrag() {
            guard isTouching, !isHeld, let view else { return }
            isTouching = false
            glide = 0
            model.scroll.move(to: view.currentProgress)
            if resumesAfterDrag, model.isRecording { model.scroll.start(at: .now) }
        }
    }
}

final class PrompterUITextView: UITextView {
    var readingLine: CGFloat = 0 {
        didSet { if readingLine != oldValue { setNeedsLayout() } }
    }
    private var shown: (text: String, size: Double, isCentered: Bool)?
    private var scrollMap = ScrollMap()
    private var measuredWidth: CGFloat = 0

    private static func font(size: Double) -> UIFont { .systemFont(ofSize: size, weight: .semibold) }
    private static func lineSpacing(size: Double) -> CGFloat { size * 0.2 }
    static func lineHeight(size: Double) -> CGFloat { font(size: size).lineHeight + lineSpacing(size: size) }

    func show(_ text: String, size: Double, isCentered: Bool) {
        guard shown?.text != text || shown?.size != size || shown?.isCentered != isCentered else { return }
        shown = (text, size, isCentered)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = Self.lineSpacing(size: size)
        paragraph.alignment = isCentered ? .center : .natural
        // Keeps the letters readable over a bright picture.
        let shadow = NSShadow()
        shadow.shadowColor = UIColor.black.withAlphaComponent(0.5)
        shadow.shadowOffset = CGSize(width: 0, height: 1)
        shadow.shadowBlurRadius = 3
        attributedText = NSAttributedString(string: text, attributes: [
            .font: Self.font(size: size),
            .foregroundColor: UIColor.white,
            .paragraphStyle: paragraph,
            .shadow: shadow,
        ])
        measuredWidth = 0
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The room below the last line lets it reach the reading line too.
        let inset = UIEdgeInsets(top: readingLine, left: 0, bottom: bounds.height, right: 0)
        if textContainerInset != inset { textContainerInset = inset }
        if measuredWidth != bounds.width {
            measuredWidth = bounds.width
            layoutManager.ensureLayout(for: textContainer)
            scrollMap = makeScrollMap()
        }
    }

    private func makeScrollMap() -> ScrollMap {
        let string = textStorage.string as NSString
        var lines: [ScrollMap.Line] = []
        var words = 0
        var lineEnd = 0
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length),
                                   options: [.byWords, .substringNotRequired]) { _, word, _, _ in
            if word.location >= lineEnd {
                var glyphs = NSRange()
                let glyph = self.layoutManager.glyphIndexForCharacter(at: word.location)
                let line = self.layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &glyphs)
                lineEnd = NSMaxRange(self.layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
                lines.append((words, line.minY))
            }
            words += 1
        }
        return ScrollMap(lines: lines, words: words, height: layoutManager.usedRect(for: textContainer).height)
    }

    var currentProgress: Double { scrollMap.progress(at: contentOffset.y) }

    /// Returns false once the script is at its start or end.
    @discardableResult func scroll(by distance: CGFloat) -> Bool {
        let first = scrollMap.offset(at: 0), last = scrollMap.offset(at: 1)
        let target = contentOffset.y + distance
        contentOffset = CGPoint(x: 0, y: min(last, max(first, target)))
        return target > first && target < last
    }

    func show(progress: Double) {
        let target = CGPoint(x: 0, y: scrollMap.offset(at: progress))
        if abs(contentOffset.y - target.y) > 0.1 { contentOffset = target }
    }
}
