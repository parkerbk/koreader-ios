//
// PageTurn.swift
//
// Page-turn animation over KOReader's drawing, swipes that the page follows, and
// whether the screen may go to sleep (see frontend/apps/reader/modules/readernativepage.lua).
//

import UIKit

private enum TurnStyle: Int32 {
    case fade, slide, curl
}

/// Called with the old page still on screen: keeps a picture of it, and once
/// Lua has drawn the new page, moves from one to the other.
@MainActor
private final class PageTurn {
    static let shared = PageTurn()
    private static let duration = 0.2
    private var picture: UIView?
    private var curl: PageCurl?

    /// `spread`: two pages side by side, as in an open book.
    func turn(_ style: TurnStyle, forward: Bool, spread: Bool) {
        finish()
        guard let window = ko_ios_main_window(), let page = window.rootViewController?.view,
              let picture = page.snapshotView(afterScreenUpdates: false) else { return }
        let style = UIAccessibility.isReduceMotionEnabled ? .fade : style
        let curl = style == .curl ? PageCurl(page: page, spread: spread) : nil
        picture.frame = page.frame
        picture.isUserInteractionEnabled = false
        window.insertSubview(picture, aboveSubview: page)
        self.picture = picture
        self.curl = curl
        // On screen before the new page is drawn under it.
        CATransaction.flush()
        if let curl {
            curl.start(over: picture, forward: forward) { [weak self] in
                if let self, self.picture === picture { self.finish() }
            }
            return
        }
        DispatchQueue.main.async {
            guard self.picture === picture else { return }
            CATransaction.begin()
            CATransaction.setCompletionBlock {
                MainActor.assumeIsolated {
                    if self.picture === picture { self.finish() }
                }
            }
            if style == .slide {
                let width = (forward ? 1 : -1) * page.bounds.width
                page.layer.add(self.animation("transform.translation.x", from: width, to: 0), forKey: "turn")
                picture.layer.add(self.animation("transform.translation.x", from: 0, to: -width), forKey: "turn")
            } else {
                picture.layer.add(self.animation("opacity", from: 1, to: 0), forKey: "turn")
            }
            CATransaction.commit()
        }
    }

    /// The next turn doesn't wait for this one.
    func finish() {
        curl?.remove()
        curl = nil
        picture?.removeFromSuperview()
        picture = nil
        ko_ios_main_window()?.rootViewController?.view.layer.removeAnimation(forKey: "turn")
    }

    private func animation(_ key: String, from: CGFloat, to: CGFloat) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: key)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = Self.duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = false
        return animation
    }
}

/// A swipe the page follows. A picture of the page moves with the finger while
/// Lua turns the page under it; let go early, it slides back and Lua turns back.
@MainActor
private final class PageDrag: NSObject, UIGestureRecognizerDelegate {
    static let shared = PageDrag()
    /// Held this long, a touch selects text (HOLD_INTERVAL_MS in gesturedetector.lua).
    private static let holdDuration = 0.45

    private let recognizer = UIPanGestureRecognizer()
    private var allowed = (left: false, right: false)
    private var notAtEdges = false
    private var touchStart: TimeInterval = 0
    private var picture: UIView?
    private var goesLeft = false
    /// Slid back, but Lua hasn't drawn the old page under it yet.
    private var turningBack = false

    override init() {
        super.init()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delaysTouchesEnded = false
        recognizer.delegate = self
        recognizer.addTarget(self, action: #selector(dragged))
    }

    func allow(left: Bool, right: Bool, notAtEdges: Bool) {
        allowed = (left, right)
        self.notAtEdges = notAtEdges
        // The book closed before it could turn back.
        if !left, !right, turningBack { remove() }
        if (left || right), recognizer.view == nil {
            ko_ios_main_window()?.rootViewController?.view.addGestureRecognizer(recognizer)
        }
    }

    /// The old page is drawn; it's on screen a frame or two later.
    func done() {
        let old = picture
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.035) { [self] in
            guard turningBack, picture === old else { return }
            remove()
        }
    }

    // Bars and covers lie over the page, and their touches are their own.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        touchStart = touch.timestamp
        return touch.view === recognizer.view && touch.type == .direct
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard !turningBack, let page = recognizer.view, !UIAccessibility.isVoiceOverRunning,
              ProcessInfo.processInfo.systemUptime - touchStart < Self.holdDuration else { return false }
        let move = recognizer.translation(in: page)
        guard abs(move.x) > 1.5 * abs(move.y), move.x < 0 ? allowed.left : allowed.right else { return false }
        if notAtEdges {
            let y = recognizer.location(in: page).y - move.y
            guard (page.bounds.height / 8 ... page.bounds.height * 7 / 8).contains(y) else { return false }
        }
        // Not known later: the translation starts over at zero.
        goesLeft = move.x < 0
        return true
    }

    @objc private func dragged() {
        guard let page = recognizer.view else { return }
        switch recognizer.state {
        case .began: begin(over: page)
        case .changed: move(to: recognizer.translation(in: page).x)
        case .ended:
            // Where it would get to by itself decides.
            let end = recognizer.translation(in: page).x + 0.15 * recognizer.velocity(in: page).x
            settle(turned: (goesLeft ? -end : end) > page.bounds.width * 0.25)
        case .cancelled, .failed: settle(turned: false)
        default: break
        }
    }

    private func begin(over page: UIView) {
        PageTurn.shared.finish()
        remove()
        guard let window = page.window, let picture = page.snapshotView(afterScreenUpdates: false) else { return }
        picture.frame = page.frame
        picture.isUserInteractionEnabled = false
        picture.layer.shadowOpacity = 0.25
        picture.layer.shadowRadius = 8
        picture.layer.shadowPath = CGPath(rect: picture.bounds, transform: nil)
        window.insertSubview(picture, aboveSubview: page)
        self.picture = picture
        move(to: recognizer.translation(in: page).x)
        // On screen before the new page is drawn under it.
        CATransaction.flush()
        postScreenEvent("page", "drag", ["left": goesLeft])
    }

    private func move(to x: CGFloat) {
        picture?.transform = CGAffineTransform(translationX: goesLeft ? min(x, 0) : max(x, 0), y: 0)
    }

    private func settle(turned: Bool) {
        guard let picture else { return }
        let width = picture.bounds.width
        let left = turned ? width - abs(picture.transform.tx) : abs(picture.transform.tx)
        turningBack = !turned
        // Reduce Motion doesn't apply up to here: the finger moved it.
        let duration = UIAccessibility.isReduceMotionEnabled ? 0 : 0.1 + 0.12 * left / width
        UIView.animate(withDuration: duration, delay: 0, options: .curveEaseOut) {
            // The shadow has to be off the screen too.
            let away = (width + 24) * (self.goesLeft ? -1 : 1)
            picture.transform = turned ? CGAffineTransform(translationX: away, y: 0) : .identity
        } completion: { _ in
            guard self.picture === picture else { return }
            if turned { self.remove() } else { postScreenEvent("page", "drag_cancelled") }
        }
    }

    func remove() {
        picture?.removeFromSuperview()
        picture = nil
        turningBack = false
    }
}

/// A page that curls over like paper: UIKit's own, between pictures of the old
/// and the new page. A spread turns around its middle, one page's back being
/// the next page.
@MainActor
private final class PageCurl {
    private let page: UIView
    private let spread: Bool
    private let controller: UIPageViewController
    private var removed = false

    init(page: UIView, spread: Bool) {
        self.page = page
        self.spread = spread
        controller = UIPageViewController(
            transitionStyle: .pageCurl, navigationOrientation: .horizontal,
            options: [.spineLocation: (spread ? UIPageViewController.SpineLocation.mid : .min).rawValue])
        controller.isDoubleSided = spread
        controller.view.isUserInteractionEnabled = false
        // UIKit's own pace is made for a finger, and slow after a tap.
        controller.view.layer.speed = 1.6
        controller.view.frame = page.frame
        controller.setViewControllers(pictures(), direction: .forward, animated: false)
    }

    /// The new page is drawn in this turn of the run loop and on screen, where a
    /// picture of it can be taken, a frame or two later.
    func start(over picture: UIView, forward: Bool, done: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.035) { [self] in
            guard !removed, let window = picture.window else { return }
            window.insertSubview(controller.view, aboveSubview: picture)
            controller.view.layoutIfNeeded()
            controller.setViewControllers(pictures(), direction: forward ? .forward : .reverse, animated: true) { _ in
                done()
            }
        }
    }

    func remove() {
        removed = true
        controller.view.removeFromSuperview()
    }

    /// What's on the page now, as one page or two.
    private func pictures() -> [UIViewController] {
        let bounds = page.bounds
        guard spread else { return [picture(of: bounds)] }
        let (left, right) = bounds.divided(atDistance: (bounds.width / 2).rounded(), from: .minXEdge)
        return [picture(of: left), picture(of: right)]
    }

    private func picture(of rect: CGRect) -> UIViewController {
        let controller = UIViewController()
        controller.view.backgroundColor = .systemBackground
        if let picture = page.resizableSnapshotView(from: rect, afterScreenUpdates: false, withCapInsets: .zero) {
            picture.frame = controller.view.bounds
            picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            controller.view.addSubview(picture)
        }
        return controller
    }
}

/// `style`: 0 fade, 1 slide, 2 curl.
@_cdecl("ko_ios_page_turn")
public func ko_ios_page_turn(_ style: Int32, _ forward: Bool, _ spread: Bool) {
    MainActor.assumeIsolated {
        PageTurn.shared.turn(TurnStyle(rawValue: style) ?? .fade, forward: forward, spread: spread)
    }
}

/// Which swipes the page follows; `not_at_edges` leaves those along the top and
/// bottom to KOReader.
@_cdecl("ko_ios_page_drag_allow")
public func ko_ios_page_drag_allow(_ left: Bool, _ right: Bool, _ not_at_edges: Bool) {
    MainActor.assumeIsolated { PageDrag.shared.allow(left: left, right: right, notAtEdges: not_at_edges) }
}

/// Lua has turned back after "drag_cancelled".
@_cdecl("ko_ios_page_drag_done")
public func ko_ios_page_drag_done() {
    MainActor.assumeIsolated { PageDrag.shared.done() }
}

@_cdecl("ko_ios_keep_awake")
public func ko_ios_keep_awake(_ on: Bool) {
    MainActor.assumeIsolated { UIApplication.shared.isIdleTimerDisabled = on }
}
