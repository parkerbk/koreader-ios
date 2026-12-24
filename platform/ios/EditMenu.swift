//
// EditMenu.swift
//
// The system edit menu at a selection on the page: the actions for selected
// text and for a highlight (see frontend/ui/widget/nativeeditmenu.lua). Lua
// sends the items and the selection's rectangle as JSON; the chosen item, or
// the menu going away, comes back through the bridge on channel 16.
//
// Also the system share sheet, for "Share Text".
//

import UIKit
import os

private let editMenuChannel: UInt32 = 16

private enum EditMenuEvent: Int32 {
    case select = 1
    case dismissed = 2
}

private struct QueuedEditMenuEvent: Sendable {
    let event: EditMenuEvent
    let menu: Int32
    let item: Int32
}

private let editMenuQueue = OSAllocatedUnfairLock(initialState: [QueuedEditMenuEvent]())

private func post(_ event: EditMenuEvent, menu: Int, item: Int = 0) {
    editMenuQueue.withLock {
        $0.append(QueuedEditMenuEvent(event: event, menu: Int32(menu), item: Int32(item)))
    }
    ko_ios_bridge_notify(editMenuChannel)
}

private struct EditMenuItem: Decodable {
    let id: Int
    let title: String
    var symbol: String?
    var destructive: Bool?
}

private struct EditMenuRequest: Decodable {
    /// Tells this menu's events apart from an earlier one's.
    let menu: Int
    let items: [EditMenuItem]
    /// The selection, in the window's pixels (KOReader's screen coordinates).
    let x: Double
    let y: Double
    let w: Double
    let h: Double
    /// KOReader's screen size, which spans the view.
    let screen_w: Double
    let screen_h: Double
    var dark: Bool?
}

/// A see-through view that lets every touch through to SDL's view below. It
/// has to take part in hit-testing for the edit menu to present from it.
private final class PassThroughView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// Owns the interaction, on a see-through view over SDL's view: a tap outside
/// the menu still reaches KOReader, which closes it.
@MainActor
private final class EditMenuHost: NSObject, @preconcurrency UIEditMenuInteractionDelegate {
    static let shared = EditMenuHost()

    private var overlay: UIView?
    private var interaction: UIEditMenuInteraction?
    private var request: EditMenuRequest?
    private var chosen = false
    private var showing = false
    private var dismissing = false
    private var pending: EditMenuRequest?

    private func prepareOverlay() -> UIView? {
        guard let root = ko_ios_main_window()?.rootViewController?.view else { return nil }
        if let overlay, overlay.superview === root {
            root.bringSubviewToFront(overlay)
            return overlay
        }
        let view = PassThroughView(frame: root.bounds)
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.backgroundColor = .clear
        let interaction = UIEditMenuInteraction(delegate: self)
        view.addInteraction(interaction)
        root.addSubview(view)
        overlay = view
        self.interaction = interaction
        return view
    }

    func show(_ next: EditMenuRequest) {
        // A menu chosen from another menu waits for the first to finish going.
        if showing || dismissing {
            pending = next
            if showing && !dismissing {
                interaction?.dismissMenu()
            }
            return
        }
        guard let overlay = prepareOverlay(), let interaction else {
            NSLog("ko_ios_editmenu_show: no view to show the menu from")
            post(.dismissed, menu: next.menu)
            return
        }
        overlay.overrideUserInterfaceStyle = next.dark == true ? .dark : .unspecified
        request = next
        chosen = false
        showing = true
        let rect = targetRect(for: next, in: overlay)
        let configuration = UIEditMenuConfiguration(
            identifier: next.menu as NSNumber,
            sourcePoint: CGPoint(x: rect.midX, y: rect.minY)
        )
        configuration.preferredArrowDirection = .automatic
        interaction.presentEditMenu(with: configuration)
    }

    func dismiss(menu: Int) {
        if pending?.menu == menu {
            pending = nil
        }
        guard request?.menu == menu, showing else { return }
        chosen = true // Lua closed it: it needs no dismissed event.
        interaction?.dismissMenu()
    }

    private func targetRect(for request: EditMenuRequest, in view: UIView) -> CGRect {
        // KOReader's screen spans the view: map its pixels onto the view's
        // points, whatever scale the framebuffer was made at.
        let sx = view.bounds.width / max(request.screen_w, 1)
        let sy = view.bounds.height / max(request.screen_h, 1)
        let rect = CGRect(
            x: request.x * sx,
            y: request.y * sy,
            width: max(request.w * sx, 1),
            height: max(request.h * sy, 1)
        )
        return rect.intersection(view.bounds).isNull ? CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1) : rect
    }

    // MARK: UIEditMenuInteractionDelegate

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction,
        menuFor configuration: UIEditMenuConfiguration,
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        guard let request else { return nil }
        let menuID = request.menu
        let actions = request.items.map { item in
            UIAction(
                title: item.title,
                image: item.symbol.flatMap { UIImage(systemName: $0) },
                attributes: item.destructive == true ? .destructive : []
            ) { [weak self] _ in
                self?.chosen = true
                post(.select, menu: menuID, item: item.id)
            }
        }
        return UIMenu(children: actions)
    }

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction,
        targetRectFor configuration: UIEditMenuConfiguration
    ) -> CGRect {
        guard let request, let overlay else { return .null }
        return targetRect(for: request, in: overlay)
    }

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction,
        willDismissMenuFor configuration: UIEditMenuConfiguration,
        animator: any UIEditMenuInteractionAnimating
    ) {
        dismissing = true
        let menuID = request?.menu ?? 0
        animator.addCompletion { [weak self] in
            guard let self else { return }
            if !self.chosen {
                post(.dismissed, menu: menuID)
            }
            self.showing = false
            self.dismissing = false
            self.request = nil
            if let next = self.pending {
                self.pending = nil
                self.show(next)
            }
        }
    }
}

// MARK: - C entry points

/// Shows the edit menu at the selection.
@_cdecl("ko_ios_editmenu_show")
public func ko_ios_editmenu_show(_ json: UnsafePointer<CChar>) {
    let data = Data(bytes: json, count: strlen(json))
    DispatchQueue.main.async {
        do {
            let request = try JSONDecoder().decode(EditMenuRequest.self, from: data)
            EditMenuHost.shared.show(request)
        } catch {
            NSLog("ko_ios_editmenu_show: bad request: %@", String(describing: error))
        }
    }
}

/// Takes the menu down without reporting it as dismissed.
@_cdecl("ko_ios_editmenu_dismiss")
public func ko_ios_editmenu_dismiss(_ menu: Int32) {
    DispatchQueue.main.async {
        EditMenuHost.shared.dismiss(menu: Int(menu))
    }
}

/// Returns the next event (0 when there's none) and fills in its menu and item.
@_cdecl("ko_ios_editmenu_poll")
public func ko_ios_editmenu_poll(_ menu: UnsafeMutablePointer<Int32>, _ item: UnsafeMutablePointer<Int32>) -> Int32 {
    let next = editMenuQueue.withLock { queue -> QueuedEditMenuEvent? in
        queue.isEmpty ? nil : queue.removeFirst()
    }
    guard let next else { return 0 }
    menu.pointee = next.menu
    item.pointee = next.item
    return next.event.rawValue
}

/// Shows the system share sheet for some text.
@_cdecl("ko_ios_share_text")
public func ko_ios_share_text(_ text: UnsafePointer<CChar>) {
    let string = String(cString: text)
    DispatchQueue.main.async {
        guard let presenter = ko_ios_top_view_controller() else { return }
        shareItems([string], from: presenter)
    }
}

@MainActor
func shareItems(_ items: [Any], from presenter: UIViewController) {
    let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
    if let popover = controller.popoverPresentationController {
        // iPad: anchor it at the middle of the screen, with no arrow.
        popover.sourceView = presenter.view
        popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 0, height: 0)
        popover.permittedArrowDirections = []
    }
    presenter.present(controller, animated: true)
}
