//
// PageAccessibility.swift
//
// The page is drawn pixels, which VoiceOver can't read. This lays its text over
// it as one element, and turns pages for it (see
// frontend/apps/reader/modules/readernativepage.lua).
//

import UIKit

@MainActor
private final class PageElementView: UIView {
    static let shared = PageElementView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        // Reading aloud goes on to the next page by itself.
        accessibilityTraits = [.staticText, .causesPageTurn]
        accessibilityHint = "Double-tap for the reading controls. Swipe left or right with three fingers to turn the page."
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        NotificationCenter.default.addObserver(self, selector: #selector(statusChanged),
                                               name: UIAccessibility.voiceOverStatusDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Touches are KOReader's.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

    @objc private func statusChanged() {
        postScreenEvent("page", "voiceover")
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        switch direction {
        case .left, .next, .down: postScreenEvent("page", "turn", ["by": 1])
        case .right, .previous, .up: postScreenEvent("page", "turn", ["by": -1])
        @unknown default: return false
        }
        return true
    }

    override func accessibilityActivate() -> Bool {
        postScreenEvent("page", "controls")
        return true
    }

    func show(_ text: String?, page: String) {
        guard let text, let root = ko_ios_main_window()?.rootViewController?.view else {
            removeFromSuperview()
            return
        }
        let isTurn = superview != nil && accessibilityLabel != text
        accessibilityLabel = text
        if superview !== root {
            frame = root.bounds
            root.insertSubview(self, at: 0)
            UIAccessibility.post(notification: .screenChanged, argument: self)
        } else if isTurn {
            UIAccessibility.post(notification: .pageScrolled, argument: page)
        }
    }
}

/// Whether the page's text is wanted.
@_cdecl("ko_ios_voiceover_is_on")
public func ko_ios_voiceover_is_on() -> Bool {
    MainActor.assumeIsolated {
        _ = PageElementView.shared // listens from here on
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["KO_VOICEOVER"] != nil { return true }
        #endif
        return UIAccessibility.isVoiceOverRunning
    }
}

/// `text` is NULL to take the element away.
@_cdecl("ko_ios_page_text")
public func ko_ios_page_text(_ text: UnsafePointer<CChar>?, _ page: UnsafePointer<CChar>) {
    let text = text.map { String(cString: $0) }
    let page = String(cString: page)
    MainActor.assumeIsolated { PageElementView.shared.show(text, page: page) }
}
