//
// PageTurn.swift
//
// Page-turn animation over KOReader's drawing, and whether the screen may go to
// sleep (see frontend/apps/reader/modules/readernativepage.lua).
//

import UIKit

/// Called with the old page still on screen: keeps a picture of it, and once
/// Lua has drawn the new page, moves from one to the other.
@MainActor
private final class PageTurn {
    static let shared = PageTurn()
    private static let duration = 0.28
    private var picture: UIView?

    func turn(slide: Bool, forward: Bool) {
        finish()
        guard let window = ko_ios_main_window(), let page = window.rootViewController?.view,
              let picture = page.snapshotView(afterScreenUpdates: false) else { return }
        picture.frame = page.frame
        picture.isUserInteractionEnabled = false
        window.insertSubview(picture, aboveSubview: page)
        self.picture = picture
        // On screen before the new page is drawn under it.
        CATransaction.flush()
        let slides = slide && !UIAccessibility.isReduceMotionEnabled
        DispatchQueue.main.async {
            guard self.picture === picture else { return }
            CATransaction.begin()
            CATransaction.setCompletionBlock {
                MainActor.assumeIsolated {
                    if self.picture === picture { self.finish() }
                }
            }
            if slides {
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

@_cdecl("ko_ios_page_turn")
public func ko_ios_page_turn(_ slide: Bool, _ forward: Bool) {
    MainActor.assumeIsolated { PageTurn.shared.turn(slide: slide, forward: forward) }
}

@_cdecl("ko_ios_keep_awake")
public func ko_ios_keep_awake(_ on: Bool) {
    MainActor.assumeIsolated { UIApplication.shared.isIdleTimerDisabled = on }
}
