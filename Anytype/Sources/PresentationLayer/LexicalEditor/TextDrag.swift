import UIKit

/// Dragging highlighted text. A long press on it lifts a copy that follows the finger, a caret shows where it
/// would land, and letting go moves the text there.
@MainActor
final class TextDrag: NSObject, UIGestureRecognizerDelegate {
    /// The text in `range` was dropped at `location`, both in the text view's text.
    var onDrop: (_ range: NSRange, _ location: Int) -> Void = { _, _ in }

    private let textView: UITextView
    private var drag: Drag?
    private lazy var scroller = EdgeScroller(scrollView: textView) { [weak self] in self?.move(to: $0) }

    private struct Drag {
        let range: NSRange
        let lifted: UIView
        let caret: UIView
        /// The finger's place on the lifted text.
        let grab: CGPoint
        var location: Int?
    }

    init(textView: UITextView) {
        self.textView = textView
        super.init()
        let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed))
        press.minimumPressDuration = 0.3
        press.delegate = self
        textView.addGestureRecognizer(press)
    }

    // MARK: Gesture

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        textView.isEditable && textView.isFirstResponder && textView.selectedRange.length > 0 && selectionRects().contains { $0.contains(touch.location(in: textView)) }
    }

    /// The text view's own presses wait for this one, which gives up straight away off the highlighted text.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        guard other !== textView.panGestureRecognizer, !(other is UITapGestureRecognizer), let view = other.view else { return false }
        return view.isDescendant(of: textView)
    }

    @objc private func pressed(_ press: UILongPressGestureRecognizer) {
        let point = press.location(in: textView)
        switch press.state {
        case .began: lift(at: point)
        case .changed: move(to: point)
        case .ended: drop()
        default: end()
        }
    }

    // MARK: Drag

    private func lift(at point: CGPoint) {
        let rects = selectionRects()
        guard let bounds = rects.reduce(nil, { $0?.union($1) ?? $1 }) else { return }
        let lifted = liftedView(rects, in: bounds)
        textView.addSubview(lifted)
        let caret = UIView()
        caret.backgroundColor = .Control.accent100
        caret.layer.cornerRadius = 1
        caret.isHidden = true
        textView.addSubview(caret)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        drag = Drag(range: textView.selectedRange, lifted: lifted, caret: caret, grab: CGPoint(x: point.x - bounds.minX, y: point.y - bounds.minY))
    }

    private func move(to point: CGPoint) {
        guard var drag else { return }
        scroller.follow(point)
        drag.lifted.frame.origin = CGPoint(x: point.x - drag.grab.x, y: point.y - drag.grab.y)
        guard let position = textView.closestPosition(to: point) else { return }
        let location = textView.offset(from: textView.beginningOfDocument, to: position)
        // Inside the text being moved it would land where it already is.
        let isHome = location >= drag.range.location && location <= NSMaxRange(drag.range)
        drag.location = isHome ? nil : location
        drag.caret.isHidden = isHome
        let caretRect = textView.caretRect(for: position)
        drag.caret.frame = CGRect(x: caretRect.midX - 1, y: caretRect.minY, width: 2, height: caretRect.height)
        self.drag = drag
    }

    private func drop() {
        if let drag, let location = drag.location {
            onDrop(drag.range, location)
        }
        end()
    }

    private func end() {
        scroller.stop()
        drag?.lifted.removeFromSuperview()
        drag?.caret.removeFromSuperview()
        drag = nil
    }

    // MARK: Geometry

    private func selectionRects() -> [CGRect] {
        guard let range = textView.selectedTextRange else { return [] }
        return textView.selectionRects(for: range).map(\.rect).filter { !$0.isEmpty }
    }

    /// The highlighted text alone, cut out of the page and floating above it.
    private func liftedView(_ rects: [CGRect], in bounds: CGRect) -> UIView {
        let card = UIView(frame: bounds)
        card.layer.shadowColor = UIColor.black.cgColor
        card.layer.shadowOpacity = 0.18
        card.layer.shadowRadius = 8
        card.layer.shadowOffset = CGSize(width: 0, height: 3)
        guard let snapshot = textView.resizableSnapshotView(from: bounds, afterScreenUpdates: false, withCapInsets: .zero) else { return card }
        snapshot.frame = card.bounds
        let path = UIBezierPath()
        for rect in rects {
            path.append(UIBezierPath(roundedRect: rect.offsetBy(dx: -bounds.minX, dy: -bounds.minY).insetBy(dx: -2, dy: 0), cornerRadius: 4))
        }
        let mask = CAShapeLayer()
        mask.path = path.cgPath
        snapshot.layer.mask = mask
        card.addSubview(snapshot)
        card.layer.shadowPath = path.cgPath
        return card
    }
}
