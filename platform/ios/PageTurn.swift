//
// PageTurn.swift
//
// Page-turn animation over KOReader's drawing, and whether the screen may go to
// sleep (see frontend/apps/reader/modules/readernativepage.lua).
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
    private static let duration = 0.28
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
    private func finish() {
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

@_cdecl("ko_ios_keep_awake")
public func ko_ios_keep_awake(_ on: Bool) {
    MainActor.assumeIsolated { UIApplication.shared.isIdleTimerDisabled = on }
}
