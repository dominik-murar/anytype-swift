import UIKit

/// Scrolls the page while a dragging finger rests near its top or bottom edge, and reports where the finger now
/// sits in the content, so the drag can follow it.
@MainActor
final class EdgeScroller: NSObject {
    private let scrollView: UIScrollView
    private let onScroll: (CGPoint) -> Void
    private var link: CADisplayLink?
    /// The finger in the visible area, which stays put while the content scrolls under it.
    private var finger: CGPoint = .zero

    init(scrollView: UIScrollView, onScroll: @escaping (CGPoint) -> Void) {
        self.scrollView = scrollView
        self.onScroll = onScroll
    }

    /// The finger moved to `point`, in content coordinates.
    func follow(_ point: CGPoint) {
        finger = CGPoint(x: point.x, y: point.y - scrollView.contentOffset.y)
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick() {
        let edge: CGFloat = 90
        let visible = scrollView.bounds.height
        let step: CGFloat = finger.y < edge ? -8 : finger.y > visible - edge ? 8 : 0
        guard step != 0 else { return }
        let top = -scrollView.adjustedContentInset.top
        let bottom = max(top, scrollView.contentSize.height - visible + scrollView.adjustedContentInset.bottom)
        let offset = min(max(scrollView.contentOffset.y + step, top), bottom)
        guard offset != scrollView.contentOffset.y else { return }
        scrollView.contentOffset.y = offset
        onScroll(CGPoint(x: finger.x, y: finger.y + offset))
    }
}
