//
// GotoSheet.swift
//
// Go to a page: a short sheet with a page field and a slider, in place of
// KOReader's go-to dialog and its skim widget (see
// frontend/apps/reader/modules/readernativegoto.lua). Dragging the slider
// turns the page under the sheet as it goes. What the user does comes back
// through the bridge on channel 32.
//

import SwiftUI
import UIKit
import os

private let gotoChannel: UInt32 = 32

private enum GotoEvent: Int32 {
    case slide = 1      // number: the page to show
    case submit = 2     // text: what was typed
    case pin = 3
    case gotoPinned = 4
    case back = 5       // back to the page the sheet opened on
    case dismissed = 6
    case step = 7       // number: pages to move by (-1 or 1)
    case pages = 8      // to the grid of all pages
}

private struct QueuedGotoEvent: Sendable {
    let event: GotoEvent
    let number: Int32
    let text: String
}

private let gotoQueue = OSAllocatedUnfairLock(initialState: [QueuedGotoEvent]())

private func post(_ event: GotoEvent, number: Int = 0, text: String = "") {
    gotoQueue.withLock {
        $0.append(QueuedGotoEvent(event: event, number: Int32(number), text: text))
    }
    ko_ios_bridge_notify(gotoChannel)
}

struct GotoSnapshot: Decodable, Equatable {
    var page: Int
    var pages: Int
    /// The current page as the reader shows it: a page label, or the number.
    var label: String?
    /// "Page 12 of 300 · 4%", or with labels.
    var status: String?
    /// The chapter the current page is in.
    var chapter: String?
    var start_page: Int?
    var start_label: String?
    var has_pinned: Bool?
    var dark: Bool?
}

@MainActor
@Observable
final class GotoModel {
    var snapshot = GotoSnapshot(page: 1, pages: 1)
    var sliderValue: Double = 1
    var dragging = false
    var text = ""

    func apply(_ next: GotoSnapshot) {
        snapshot = next
        if !dragging {
            sliderValue = Double(next.page)
        }
    }
}

struct GotoView: View {
    @Bindable var model: GotoModel

    private var snapshot: GotoSnapshot { model.snapshot }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(snapshot.chapter ?? " ")
                        .font(.headline)
                        .lineLimit(1)
                    Text(snapshot.status ?? "")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                HStack(spacing: 12) {
                    Button("Previous page", systemImage: "chevron.left") {
                        post(.step, number: -1)
                    }
                    .labelStyle(.iconOnly)
                    .disabled(snapshot.page <= 1)
                    Slider(
                        value: $model.sliderValue,
                        in: 1...Double(max(snapshot.pages, 2)),
                        step: 1
                    ) { editing in
                        model.dragging = editing
                        if !editing {
                            post(.slide, number: Int(model.sliderValue))
                        }
                    }
                    .onChange(of: model.sliderValue) { _, value in
                        // Turn the page as the thumb moves, not only at the end.
                        if model.dragging {
                            post(.slide, number: Int(value))
                        }
                    }
                    .accessibilityLabel("Page")
                    .accessibilityValue(snapshot.status ?? "")
                    Button("Next page", systemImage: "chevron.right") {
                        post(.step, number: 1)
                    }
                    .labelStyle(.iconOnly)
                    .disabled(snapshot.page >= snapshot.pages)
                }
                GotoPageField(model: model)
                if let start = snapshot.start_page, start != snapshot.page {
                    Button("Back to page \(snapshot.start_label ?? String(start))", systemImage: "arrow.uturn.backward") {
                        post(.back)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .navigationTitle("Go to")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") {
                        GotoHost.shared.dismissByUser()
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("All pages", systemImage: "square.grid.3x3") {
                        post(.pages)
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu("Pin", systemImage: "pin") {
                        Button("Pin current page", systemImage: "pin") {
                            post(.pin)
                        }
                        if snapshot.has_pinned == true {
                            Button("Go to pinned page", systemImage: "arrow.right.circle") {
                                post(.gotoPinned)
                            }
                        }
                    }
                }
            }
        }
        .preferredColorScheme(snapshot.dark == true ? .dark : nil)
    }
}

/// Its own view, so typing redraws only the field and its button.
private struct GotoPageField: View {
    @Bindable var model: GotoModel
    @FocusState private var fieldFocused: Bool

    var body: some View {
        HStack(spacing: 12) {
            TextField("Page or %", text: $model.text)
                .keyboardType(.numbersAndPunctuation)
                .textFieldStyle(.roundedBorder)
                .submitLabel(.go)
                .focused($fieldFocused)
                .onSubmit(submit)
            Button("Go", action: submit)
                .buttonStyle(.borderedProminent)
                .disabled(model.text.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private func submit() {
        // A stray comma or period next to the number is a slip on this keyboard.
        let text = model.text.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ",.")))
        guard !text.isEmpty else { return }
        fieldFocused = false
        post(.submit, text: text)
        model.text = ""
    }
}

@MainActor
final class GotoHost: NSObject, UIAdaptivePresentationControllerDelegate {
    static let shared = GotoHost()

    let model = GotoModel()
    private var controller: UIHostingController<GotoView>?
    private var wantVisible = false
    private var transitioning = false

    func show(_ snapshot: GotoSnapshot) {
        model.apply(snapshot)
        controller?.setSheetStyle(snapshot.dark == true ? .dark : .unspecified)
        wantVisible = true
        reconcile()
    }

    func close() {
        wantVisible = false
        reconcile()
    }

    func dismissByUser() {
        wantVisible = false
        reconcile()
        post(.dismissed)
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        wantVisible = false
        post(.dismissed)
    }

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
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.reconcile()
            }
            return
        }
        let host = controller ?? UIHostingController(rootView: GotoView(model: model))
        controller = host
        host.modalPresentationStyle = .pageSheet
        host.setSheetStyle(model.snapshot.dark == true ? .dark : .unspecified)
        if let sheet = host.sheetPresentationController {
            // Short, so the page shows above it while the slider moves.
            let short = UISheetPresentationController.Detent.custom(identifier: .init("goto")) { _ in 260 }
            sheet.detents = [short, .medium()]
            sheet.selectedDetentIdentifier = short.identifier
            sheet.prefersGrabberVisible = true
            sheet.largestUndimmedDetentIdentifier = .medium
        }
        host.presentationController?.delegate = self
        transitioning = true
        presenter.present(host, animated: true, completion: done)
    }
}

// MARK: - C entry points

/// Shows the sheet, or updates the one on screen.
@_cdecl("ko_ios_goto_show")
public func ko_ios_goto_show(_ json: UnsafePointer<CChar>) {
    let data = Data(bytes: json, count: strlen(json))
    DispatchQueue.main.async {
        do {
            let snapshot = try JSONDecoder().decode(GotoSnapshot.self, from: data)
            GotoHost.shared.show(snapshot)
        } catch {
            NSLog("ko_ios_goto_show: bad snapshot: %@", String(describing: error))
        }
    }
}

@_cdecl("ko_ios_goto_close")
public func ko_ios_goto_close() {
    gotoQueue.withLock { $0.removeAll() }
    DispatchQueue.main.async {
        GotoHost.shared.close()
    }
}

/// Returns the next event (0 when there's none), its number, and its text
/// copied into `text` (at most `cap` bytes, with the terminating zero).
@_cdecl("ko_ios_goto_poll")
public func ko_ios_goto_poll(
    _ number: UnsafeMutablePointer<Int32>,
    _ text: UnsafeMutablePointer<CChar>,
    _ cap: Int32
) -> Int32 {
    let next = gotoQueue.withLock { queue -> QueuedGotoEvent? in
        queue.isEmpty ? nil : queue.removeFirst()
    }
    guard let next else { return 0 }
    number.pointee = next.number
    let bytes = Array(next.text.utf8.prefix(Int(max(cap, 1)) - 1))
    for (index, byte) in bytes.enumerated() {
        text[index] = CChar(bitPattern: byte)
    }
    text[bytes.count] = 0
    return next.event.rawValue
}
