// One layer over the maps that takes every mouse and trackpad event (the Mac app, an iPad
// with a pointer) and says what it means. It used to be gesture recognizers on each map
// beside the map's own: the 3D page's web view kept the mouse to itself, both moved at once,
// and a pan recognizer drops the first points of every scroll, so a wheel notch did nothing.
// Here nobody else sees the mouse. Fingers pass through to the map below, untouched.
//
// (No HexHound types: it also compiles into a small Mac test app.)
import UIKit

/// What the mouse does to a map. Points are in the layer (same frame as the map).
@MainActor
protocol PointerTarget: AnyObject {
    /// A drag: `turn` (right button, or ⌥/⌃ held) turns and tilts, else it moves the map.
    func mouseDown(at p: CGPoint, turn: Bool)
    func mouseDragged(to p: CGPoint)
    func mouseUp(at p: CGPoint)
    func mouseClick(at p: CGPoint)
    func mouseDoubleClick(at p: CGPoint)
    /// Wheel or two-finger scroll, in points as a browser counts them: negative zooms in.
    func mouseWheel(_ dy: CGFloat, at p: CGPoint)
    /// Trackpad: a sideways scroll, a pinch (zoom levels), a twist (degrees).
    func pointerPan(_ d: CGPoint, animated: Bool)
    func pointerZoom(_ levels: Double, at p: CGPoint?, animated: Bool)
    func pointerTurn(degrees: Double, tilt: Double)
    /// A button of the map's own there (compass, credits): it gets the click itself.
    func mouseBelongsToMap(at p: CGPoint) -> Bool
}

@MainActor
final class PointerLayer: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    /// The map on screen now.
    var target: () -> PointerTarget? = { nil }
    /// The right click's menu.
    var menu: ((CGPoint) -> Void)?
    /// On a Mac every touch is the mouse; elsewhere only one with a button pressed.
    var alwaysMouse = false
    /// Starts reading the mouse (not on a phone, which has none).
    static func listen() { UIWindow.readMouse }

    /// Moving less than this is still a click.
    static let slop: CGFloat = 4
    /// How long a click waits for a second one: a double click must not open what is under it.
    static let doubleClickS = 0.28

    /// Scrolls come through a scroll view's recognizer: unlike a plain pan it loses nothing.
    private let scroller = UIScrollView(frame: CGRect(x: 0, y: 0, width: 50, height: 50))
    private static let middle = CGPoint(x: 500_000, y: 500_000)
    private var lastOffset = PointerLayer.middle
    private var sideways: Bool?
    private var lastScroll = 0.0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        scroller.contentSize = CGSize(width: 1_000_000, height: 1_000_000)
        scroller.contentOffset = Self.middle
        scroller.contentInsetAdjustmentBehavior = .never
        scroller.scrollsToTop = false
        scroller.bounces = false
        scroller.alpha = 0
        scroller.delegate = self
        addSubview(scroller)
        let wheel = scroller.panGestureRecognizer
        wheel.allowedScrollTypesMask = .all
        wheel.allowedTouchTypes = []       // scrolls only
        addGestureRecognizer(wheel)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        let twist = UIRotationGestureRecognizer(target: self, action: #selector(twisted(_:)))
        for g in [pinch, twist] {
            g.allowedTouchTypes = []       // the trackpad's, not fingers on glass
            g.delegate = self
            addGestureRecognizer(g)
        }
        for g in gestureRecognizers ?? [] { g.delaysTouchesEnded = false; g.cancelsTouchesInView = false }
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Whose event is it

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard bounds.contains(point), !isHidden, let event else { return nil }
        if event.type == .touches {
            guard alwaysMouse || !event.buttonMask.isEmpty else { return nil }   // a finger
            if target()?.mouseBelongsToMap(at: point) == true { return nil }
        }
        return self
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    // MARK: Buttons

    private var held: UITouch?
    private var start = CGPoint.zero
    private var right = false
    private var turn = false
    private var dragging = false
    private var waitingClick: Task<Void, Never>?

    /// Turns and tilts: the right button, or the left with ⌥ or ⌃ held.
    static func turns(_ buttons: UIEvent.ButtonMask, _ keys: UIKeyModifierFlags) -> Bool {
        buttons.contains(.secondary) || !keys.intersection([.alternate, .control]).isEmpty
    }

    fileprivate func mouse(_ t: UITouch, _ event: UIEvent) {
        switch t.phase {
        case .began: pressed(t, event)
        case .moved: if t === held { moved(t) }
        case .ended: if t === held { released(t) }
        case .cancelled: if t === held { held = nil; if dragging { dragging = false; target()?.mouseUp(at: t.location(in: self)) } }
        default: break
        }
    }

    private func pressed(_ t: UITouch, _ event: UIEvent) {
        // a second button while one is down changes nothing
        if let h = held, h !== t, [.began, .moved, .stationary].contains(h.phase) { return }
        held = t
        start = t.location(in: self)
        right = event.buttonMask.contains(.secondary)
        turn = Self.turns(event.buttonMask, event.modifierFlags)
        dragging = false
        if t.tapCount > 1 { waitingClick?.cancel() }
    }

    private func moved(_ t: UITouch) {
        let p = t.location(in: self)
        if !dragging {
            guard hypot(p.x - start.x, p.y - start.y) >= Self.slop else { return }
            dragging = true
            target()?.mouseDown(at: start, turn: turn)
        }
        target()?.mouseDragged(to: p)
    }

    private func released(_ t: UITouch) {
        held = nil
        let p = t.location(in: self)
        if dragging { dragging = false; target()?.mouseUp(at: p); return }
        if right || turn { menu?(p); return }
        waitingClick?.cancel()
        if t.tapCount > 1 {
            if t.tapCount % 2 == 0 { target()?.mouseDoubleClick(at: p) }
            return
        }
        waitingClick = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.doubleClickS * 1e9))
            guard !Task.isCancelled else { return }
            self?.target()?.mouseClick(at: p)
        }
    }

    // MARK: Wheel and trackpad

    func scrollViewDidScroll(_ s: UIScrollView) {
        let o = s.contentOffset, d = CGPoint(x: o.x - lastOffset.x, y: o.y - lastOffset.y)
        lastOffset = o
        guard d != .zero, held == nil else { return }
        let now = CACurrentMediaTime()
        // a new scroll decides once: mostly up or down zooms, sideways moves the map
        if sideways == nil || now - lastScroll > 0.3 { sideways = abs(d.x) > abs(d.y) }
        lastScroll = now
        if sideways == true { target()?.pointerPan(CGPoint(x: -d.x, y: -d.y), animated: false) }
        else if d.y != 0 {
            // the recognizer's place wanders off with the scroll; the pointer itself stays
            let g = s.panGestureRecognizer, at = g.location(in: self), t = g.translation(in: self)
            target()?.mouseWheel(d.y, at: CGPoint(x: at.x - t.x, y: at.y - t.y))
        }
    }
    /// No glide after the wheel: one notch would run on through several zoom levels.
    func scrollViewWillEndDragging(_ s: UIScrollView, withVelocity v: CGPoint, targetContentOffset to: UnsafeMutablePointer<CGPoint>) {
        to.pointee = s.contentOffset
    }
    func scrollViewDidEndDragging(_ s: UIScrollView, willDecelerate: Bool) { if !willDecelerate { recentre() } }
    func scrollViewDidEndDecelerating(_ s: UIScrollView) { recentre() }
    /// Far from the middle after a lot of wheel: back there, so the end is never reached.
    private func recentre() {
        guard hypot(lastOffset.x - Self.middle.x, lastOffset.y - Self.middle.y) > 50_000 else { return }
        lastOffset = Self.middle
        scroller.contentOffset = Self.middle
    }

    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        guard g.state == .began || g.state == .changed, g.scale > 0 else { return }
        target()?.pointerZoom(log2(Double(g.scale)), at: g.location(in: self), animated: false)
        g.scale = 1
    }
    @objc private func twisted(_ g: UIRotationGestureRecognizer) {
        guard g.state == .began || g.state == .changed else { return }
        target()?.pointerTurn(degrees: -Double(g.rotation) * 180 / .pi, tilt: 0)
        g.rotation = 0
    }
}

// MARK: The buttons, read where every event passes

/// On a Mac the right button reaches the window, but neither recognizers nor views are told
/// about it going down or moving. So the buttons are read in the window's sendEvent, for
/// every button alike. It only looks: the event goes on as always.
extension UIWindow {
    static let readMouse: Void = {
        if let a = class_getInstanceMethod(UIWindow.self, #selector(UIWindow.sendEvent(_:))),
           let b = class_getInstanceMethod(UIWindow.self, #selector(UIWindow.hexhoundSendEvent(_:))) {
            method_exchangeImplementations(a, b)
        }
    }()

    @objc fileprivate func hexhoundSendEvent(_ event: UIEvent) {
        if event.type == .touches {
            for t in event.allTouches ?? [] { (t.view as? PointerLayer)?.mouse(t, event) }
        }
        hexhoundSendEvent(event)   // (exchanged: the original)
    }
}
