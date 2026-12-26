//
// NativeScreen.swift
//
// One way in and out for native screens: appearance, the library, iCloud and
// statistics (see frontend/ui/widget/nativescreen.lua). Lua shows a screen by
// name with a JSON snapshot, and gets back JSON events on channel 128, each
// with the screen's name, the event's name and whatever else it carries.
//
// A screen is either a sheet, or a cover: a layer over SDL's view, for the
// library, which is a place rather than a task and has sheets of its own.
//

import SwiftUI
import UIKit
import os

private let screenChannel: UInt32 = 128

private let screenQueue = OSAllocatedUnfairLock(initialState: [String]())

/// Queues an event for Lua. Values must be JSON types.
func postScreenEvent(_ screen: String, _ event: String, _ values: [String: Any] = [:]) {
    var object = values
    object["screen"] = screen
    object["event"] = event
    guard JSONSerialization.isValidJSONObject(object),
          let data = try? JSONSerialization.data(withJSONObject: object),
          let json = String(data: data, encoding: .utf8) else {
        NSLog("postScreenEvent: %@.%@ can't be sent as JSON", screen, event)
        return
    }
    screenQueue.withLock { $0.append(json) }
    ko_ios_bridge_notify(screenChannel)
}

/// A screen Lua can show. `apply` decodes the snapshot into the model its view
/// reads.
@MainActor
protocol NativeScreen: AnyObject {
    var name: String { get }
    var style: NativeScreenStyle { get }
    func apply(_ data: Data) throws
    func makeView() -> AnyView
}

enum NativeScreenStyle {
    /// `undimmed` keeps the page behind bright and visible at medium height.
    case sheet(detents: [UISheetPresentationController.Detent], undimmed: Bool)
    case cover
}

@MainActor
enum NativeScreens {
    private static var hosts: [String: NativeScreenHost] = [:]

    static func host(_ name: String) -> NativeScreenHost? {
        if let host = hosts[name] { return host }
        let screen: NativeScreen
        switch name {
        case "appearance": screen = AppearanceScreen.shared
        case "library": screen = LibraryScreen.shared
        case "assistant": screen = AssistantScreen.shared
        case "backup": screen = BackupScreen.shared
        case "status": screen = BookStatusScreen.shared
        case "stats": screen = StatsScreen.shared
        case "pages": screen = PagesScreen.shared
        case "review": screen = ReviewScreen.shared
        case "icloud": screen = CloudSettingsScreen.shared
        default: return nil
        }
        let host: NativeScreenHost
        switch screen.style {
        case .sheet(let detents, let undimmed):
            host = SheetScreenHost(screen: screen, detents: detents, undimmed: undimmed)
        case .cover:
            host = CoverScreenHost(screen: screen)
        }
        hosts[name] = host
        return host
    }
}

@MainActor
class NativeScreenHost: NSObject {
    let screen: NativeScreen

    init(screen: NativeScreen) {
        self.screen = screen
    }

    func setVisible(_ visible: Bool) {}
    func setDark(_ dark: Bool) {}

    /// The user closed the screen from the native side.
    func dismissByUser() {
        setVisible(false)
        postScreenEvent(screen.name, "dismissed")
    }
}

// MARK: - Sheet

/// Night mode for all that's shown over the page: SwiftUI's own sheets, alerts and
/// menus take the window's style, not that of the view they come from. What iOS
/// itself is set to is still in the window scene, for ko_ios_system_is_dark.
@MainActor
func matchWindow(toNight night: Bool) {
    let style: UIUserInterfaceStyle = night ? .dark : .light
    guard let window = ko_ios_main_window(), window.overrideUserInterfaceStyle != style else { return }
    window.overrideUserInterfaceStyle = style
}

extension UIViewController {
    /// The sheet's glass is the presentation's: it takes the system's style, not
    /// the content's, and white text on light glass can't be read. Call it once
    /// `modalPresentationStyle` is set.
    func setSheetStyle(_ style: UIUserInterfaceStyle) {
        overrideUserInterfaceStyle = style
        if style == .unspecified {
            presentationController?.traitOverrides.remove(UITraitUserInterfaceStyle.self)
        } else {
            presentationController?.traitOverrides.userInterfaceStyle = style
        }
        // Dark glass over a page is mid-gray, too close to the headings' own gray.
        view.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor.black.withAlphaComponent(0.55) : .clear
        }
    }
}

private final class SheetController: UIHostingController<AnyView> {
    var disappeared: (() -> Void)?

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        disappeared?()
    }
}

private final class SheetScreenHost: NativeScreenHost, UIAdaptivePresentationControllerDelegate {
    private let detents: [UISheetPresentationController.Detent]
    private let undimmed: Bool
    private var controller: SheetController?
    private var wantVisible = false
    private var transitioning = false
    private var dark = false

    init(screen: NativeScreen, detents: [UISheetPresentationController.Detent], undimmed: Bool) {
        self.detents = detents
        self.undimmed = undimmed
        super.init(screen: screen)
    }

    override func setVisible(_ visible: Bool) {
        wantVisible = visible
        reconcile()
    }

    override func setDark(_ dark: Bool) {
        self.dark = dark
        controller?.setSheetStyle(dark ? .dark : .light)
    }

    /// Only called when the user swipes the sheet away.
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        wantVisible = false
        postScreenEvent(screen.name, "dismissed")
    }

    /// Presenting and dismissing can't overlap, so a change waits for any
    /// transition on screen (this sheet's, the menu's or a dialog's) to end.
    private func reconcile() {
        guard !transitioning else { return }
        let presented = controller?.presentingViewController != nil
        guard wantVisible != presented else { return }
        let done = { [weak self] in
            guard let self else { return }
            self.transitioning = false
            self.reconcile()
        }
        if presented, let controller {
            transitioning = true
            controller.dismiss(animated: true, completion: done)
            return
        }
        guard let presenter = ko_ios_top_view_controller() else { return }
        if presenter.isBeingPresented || presenter.isBeingDismissed || ko_ios_menu_transitioning() {
            retry()
            return
        }
        // A new controller each time: its view starts at the top, not where
        // the last visit left it.
        let host = SheetController(rootView: screen.makeView())
        host.disappeared = { [weak self] in
            // A sheet it was presented over went away and took it along.
            guard let self, self.wantVisible, !self.transitioning else { return }
            self.retry()
        }
        controller = host
        host.modalPresentationStyle = .pageSheet
        host.setSheetStyle(dark ? .dark : .light)
        if let sheet = host.sheetPresentationController {
            sheet.detents = detents
            sheet.selectedDetentIdentifier = detents.first?.identifier
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = false
            if undimmed {
                sheet.largestUndimmedDetentIdentifier = .medium
            }
        }
        host.presentationController?.delegate = self
        transitioning = true
        presenter.present(host, animated: true, completion: done)
    }

    private func retry() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.reconcile()
        }
    }
}

// MARK: - Cover

/// Touches SwiftUI doesn't use would travel up to SDL's view, which would take
/// them as taps on what's under the cover: this stops them.
class TouchSinkView: UIView {
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {}
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {}
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {}
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {}
}

/// SDL's view keeps the key presses that reach it, and text fields only get
/// what a hardware keyboard types if nothing on the way up keeps it. So the
/// way up from a cover goes around SDL's view, until it's hidden: focus can
/// stay in it, and the keys that turn pages are SDL's.
private final class CoverRootView: TouchSinkView {
    override var next: UIResponder? { isHidden ? super.next : window }
}

private final class CoverScreenHost: NativeScreenHost {
    private var controller: UIHostingController<AnyView>?
    private var container: CoverRootView?
    private var dark = false

    override func setDark(_ dark: Bool) {
        self.dark = dark
        controller?.overrideUserInterfaceStyle = dark ? .dark : .light
        container?.overrideUserInterfaceStyle = dark ? .dark : .light
    }

    override func setVisible(_ visible: Bool) {
        if visible {
            guard let view = install() else {
                // SDL's window isn't up yet at launch.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                    self?.setVisible(true)
                }
                return
            }
            view.superview?.bringSubviewToFront(view)
            view.isHidden = false
        } else {
            // A search field would keep getting what's typed.
            container?.endEditing(true)
            container?.isHidden = true
        }
        container?.accessibilityViewIsModal = visible
    }

    private func install() -> UIView? {
        if let container, container.superview != nil { return container }
        guard let root = ko_ios_main_window()?.rootViewController else { return nil }
        let sink = CoverRootView(frame: root.view.bounds)
        sink.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        sink.isHidden = true
        // Nothing of the page below may come through, whatever SwiftUI leaves clear.
        sink.backgroundColor = .systemBackground
        sink.isOpaque = true
        sink.overrideUserInterfaceStyle = dark ? .dark : .light
        let host = UIHostingController(rootView: screen.makeView())
        host.overrideUserInterfaceStyle = dark ? .dark : .light
        host.view.frame = sink.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        root.addChild(host)
        sink.addSubview(host.view)
        root.view.addSubview(sink)
        host.didMove(toParent: root)
        controller = host
        container = sink
        return sink
    }
}

// MARK: - C entry points for Lua

/// Sends a screen what it shows. It doesn't show it: see ko_ios_screen_set_visible.
@_cdecl("ko_ios_screen_update")
public func ko_ios_screen_update(_ name: UnsafePointer<CChar>, _ json: UnsafePointer<CChar>, _ dark: Bool) {
    let name = String(cString: name)
    let data = Data(bytes: json, count: strlen(json))
    DispatchQueue.main.async {
        guard let host = NativeScreens.host(name) else {
            NSLog("ko_ios_screen_update: no screen %@", name)
            return
        }
        do {
            try host.screen.apply(data)
        } catch {
            NSLog("ko_ios_screen_update: bad snapshot for %@: %@", name, String(describing: error))
        }
        host.setDark(dark)
        matchWindow(toNight: dark)
    }
}

@_cdecl("ko_ios_screen_set_visible")
public func ko_ios_screen_set_visible(_ name: UnsafePointer<CChar>, _ visible: Bool) {
    let name = String(cString: name)
    DispatchQueue.main.async {
        NativeScreens.host(name)?.setVisible(visible)
    }
}

// Kept until the next call. Only Lua's thread calls ko_ios_screen_next_event.
nonisolated(unsafe) private var lastEvent: UnsafeMutablePointer<CChar>?

/// The next event as JSON, or nil when there's none. Valid until the next call.
@_cdecl("ko_ios_screen_next_event")
public func ko_ios_screen_next_event() -> UnsafePointer<CChar>? {
    free(lastEvent)
    lastEvent = nil
    let next = screenQueue.withLock { queue in
        queue.isEmpty ? nil : queue.removeFirst()
    }
    guard let next else { return nil }
    lastEvent = strdup(next)
    return UnsafePointer(lastEvent)
}
