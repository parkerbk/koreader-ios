// Wakes Lua when a native screen has something for it.
//
// Native screens (ios_menu.m, ios_dialog.m, and the Swift screens to come) keep
// their own queues of what the user did. Lua can't be called from them: it is
// further down the stack, pumping the run loop inside SDL_WaitEventTimeout. So
// when a screen queues something, it calls ko_ios_bridge_notify with its
// channel. That marks the channel and posts one SDL user event, which ends
// KOReader's wait for input; frontend/ui/nativebridge.lua then takes the
// pending channels and drains each one's queue.

import UIKit
import os

private struct BridgeState {
    var pending: UInt32 = 0
    var posted = false
}

private let state = OSAllocatedUnfairLock(initialState: BridgeState())

/// Marks `channel` (a bit, see nativebridge.lua) as having work, and wakes Lua
/// unless a wake-up is already on its way. Safe from any thread.
@_cdecl("ko_ios_bridge_notify")
public func ko_ios_bridge_notify(_ channel: UInt32) {
    let post = state.withLock { state -> Bool in
        state.pending |= channel
        if state.posted {
            return false
        }
        state.posted = true
        return true
    }
    guard post else { return }
    var event = SDL_Event()
    event.type = SDL_EVENT_USER.rawValue
    if !SDL_PushEvent(&event) {
        // The event queue is full or SDL is shutting down: let the next
        // notify try again rather than waiting forever on this one.
        state.withLock { $0.posted = false }
    }
}

/// Returns the channels with work since the last call, and clears them.
@_cdecl("ko_ios_bridge_take")
public func ko_ios_bridge_take() -> UInt32 {
    state.withLock { state in
        let pending = state.pending
        state.pending = 0
        state.posted = false
        return pending
    }
}

/// Notes when the window is touched, and leaves the touch to everyone else.
@MainActor
private final class TouchWatch: UIGestureRecognizer {
    static let shared = TouchWatch(target: nil, action: nil)
    private var isTouched = false
    private var last: TimeInterval = -1000

    func touched(within seconds: TimeInterval) -> Bool {
        if view == nil {
            cancelsTouchesInView = false
            delaysTouchesEnded = false
            ko_ios_main_window()?.addGestureRecognizer(self)
        }
        return isTouched || ProcessInfo.processInfo.systemUptime - last < seconds
    }

    // A scroll view that recognizes its own gesture doesn't end this one.
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { isTouched = true }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { ended(event) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { ended(event) }

    private func ended(_ event: UIEvent) {
        last = ProcessInfo.processInfo.systemUptime
        let left = event.allTouches?.contains { $0.phase != .ended && $0.phase != .cancelled } ?? false
        if !left { state = .failed }
    }

    override func reset() {
        isTouched = false
    }
}

/// Whether the screen is being touched or was in the last `seconds`, when work
/// that holds up the app should wait.
@_cdecl("ko_ios_touched_within")
public func ko_ios_touched_within(_ seconds: Double) -> Bool {
    MainActor.assumeIsolated { TouchWatch.shared.touched(within: seconds) }
}
