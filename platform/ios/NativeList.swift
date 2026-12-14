//
// NativeList.swift
//
// A native sheet for KOReader's lists: the table of contents, bookmarks and
// search results (see frontend/ui/widget/nativelist.lua). Lua sends the rows
// as JSON; what the user does comes back through the bridge on channel 8.
// Expanding and collapsing chapters happens here, without a round trip.
//

import SwiftUI
import UIKit
import os

private let listChannel: UInt32 = 8

private enum ListEvent: Int32 {
    case select = 1
    case action = 2
    case dismissed = 3
}

private struct QueuedEvent: Sendable {
    let event: ListEvent
    let row: Int32
    let action: Int32
}

private let listQueue = OSAllocatedUnfairLock(initialState: [QueuedEvent]())

private func post(_ event: ListEvent, row: Int = 0, action: Int = 0) {
    listQueue.withLock {
        $0.append(QueuedEvent(event: event, row: Int32(clamping: row), action: Int32(clamping: action)))
    }
    ko_ios_bridge_notify(listChannel)
}

// MARK: - Snapshot

struct ListRow: Decodable, Identifiable {
    let id: Int
    var text: String?
    /// Plain, bold, plain: a search match in its context.
    var parts: [String]?
    var detail: String?
    var caption: String?
    var trailing: String?
    var depth: Int?
    var current: Bool?
    var symbol: String?

    var plainText: String {
        if let parts { return parts.joined() }
        return text ?? ""
    }
}

struct ListAction: Decodable, Identifiable {
    let id: Int
    let title: String
    var symbol: String?
    var destructive: Bool?
}

struct ListSnapshot: Decodable {
    var key: String?
    var title: String?
    var subtitle: String?
    var style: String?
    var rows: [ListRow]?
    var row_actions: [ListAction]?
    var swipe_actions: [Int]?
    var menu: [ListAction]?
    var searchable: Bool?
    /// A tap leaves the sheet up; Lua decides what happens next.
    var stays_open: Bool?
    var scroll_to: Int?
    var dark: Bool?
    var empty: String?
}

// MARK: - Model

@MainActor
@Observable
final class NativeListModel {
    var snapshot = ListSnapshot()
    var expanded = Set<Int>()
    var query = ""
    /// Bumped when a different list opens, so the view scrolls to its current row.
    var generation = 0

    var rows: [ListRow] { snapshot.rows ?? [] }
    var isTree: Bool { snapshot.style == "tree" }

    func apply(_ new: ListSnapshot, reset: Bool) {
        snapshot = new
        if reset {
            query = ""
            expanded = ancestors(of: new.scroll_to)
            generation += 1
        }
    }

    func hasChildren(at index: Int) -> Bool {
        let rows = rows
        guard index + 1 < rows.count else { return false }
        return (rows[index + 1].depth ?? 1) > (rows[index].depth ?? 1)
    }

    /// The chapters that contain the row, so it shows when the list opens.
    private func ancestors(of id: Int?) -> Set<Int> {
        guard isTree, let id, let start = rows.firstIndex(where: { $0.id == id }) else { return [] }
        var result = Set<Int>()
        var depth = rows[start].depth ?? 1
        var index = start - 1
        while index >= 0, depth > 1 {
            let row = rows[index]
            if (row.depth ?? 1) < depth {
                result.insert(row.id)
                depth = row.depth ?? 1
            }
            index -= 1
        }
        return result
    }

    struct VisibleRow: Identifiable {
        let row: ListRow
        let depth: Int
        let hasChildren: Bool
        /// A tree shown unfiltered: the row gets its disclosure and indent.
        var showsTree = false
        var id: Int { row.id }
    }

    var visibleRows: [VisibleRow] {
        let rows = rows
        let query = query.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            return rows.filter { $0.plainText.localizedStandardContains(query) }
                .map { VisibleRow(row: $0, depth: 1, hasChildren: false) }
        }
        guard isTree else {
            return rows.map { VisibleRow(row: $0, depth: 1, hasChildren: false) }
        }
        var result: [VisibleRow] = []
        var hiddenBelow: Int?
        for (index, row) in rows.enumerated() {
            let depth = row.depth ?? 1
            if let hidden = hiddenBelow {
                if depth > hidden { continue }
                hiddenBelow = nil
            }
            let children = hasChildren(at: index)
            result.append(VisibleRow(row: row, depth: depth, hasChildren: children, showsTree: true))
            if children && !expanded.contains(row.id) {
                hiddenBelow = depth
            }
        }
        return result
    }

    func toggle(_ id: Int) {
        if expanded.contains(id) {
            expanded.remove(id)
        } else {
            expanded.insert(id)
        }
    }
}

// MARK: - Views

struct NativeListView: View {
    @Bindable var model: NativeListModel

    var body: some View {
        // Filtering and walking the tree is O(rows): do it once per update.
        let visibleRows = model.visibleRows
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    ForEach(visibleRows) { visible in
                        NativeListRowView(model: model, visible: visible)
                            .id(visible.id)
                    }
                }
                .listStyle(.plain)
                .overlay {
                    if model.rows.isEmpty {
                        ContentUnavailableView(model.snapshot.empty ?? "", systemImage: "list.bullet")
                    } else if visibleRows.isEmpty {
                        ContentUnavailableView.search(text: model.query)
                    }
                }
                .onChange(of: model.generation, initial: true) {
                    guard let target = model.snapshot.scroll_to else { return }
                    // After the rows are laid out.
                    DispatchQueue.main.async {
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
            }
            .navigationTitle(model.snapshot.title ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .listSubtitle(model.snapshot.subtitle)
            .listSearchable(model.snapshot.searchable == true, text: $model.query)
            .toolbar { toolbarContent }
        }
        .preferredColorScheme(model.snapshot.dark == true ? .dark : nil)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Close", systemImage: "xmark") {
                NativeListHost.shared.dismissByUser()
            }
        }
        if let menu = model.snapshot.menu, !menu.isEmpty {
            ToolbarItem(placement: .primaryAction) {
                Menu("More", systemImage: "ellipsis") {
                    ForEach(menu) { action in
                        Button(action.title, systemImage: action.symbol ?? "circle") {
                            post(.action, action: action.id)
                        }
                    }
                }
            }
        }
    }
}

private struct NativeListRowView: View {
    let model: NativeListModel
    let visible: NativeListModel.VisibleRow

    private var row: ListRow { visible.row }
    private var isCurrent: Bool { row.current == true }

    var body: some View {
        Button {
            NativeListHost.shared.select(row.id)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                // Not model.query: rows would all redraw on every keystroke.
                if visible.showsTree {
                    disclosure
                        .padding(.leading, CGFloat(visible.depth - 1) * 18)
                }
                if let symbol = row.symbol {
                    Image(systemName: symbol)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    title
                    if let detail = row.detail, !detail.isEmpty {
                        Text(detail)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                    if let caption = row.caption, !caption.isEmpty {
                        Text(caption)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                Spacer(minLength: 8)
                if let trailing = row.trailing, !trailing.isEmpty {
                    Text(trailing)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(.rect)
        }
        .tint(.primary)
        .listRowBackground(isCurrent ? Color.accentColor.opacity(0.12) : nil)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            ForEach(swipeActions) { action in
                Button(role: action.destructive == true ? .destructive : nil) {
                    post(.action, row: row.id, action: action.id)
                } label: {
                    Label(action.title, systemImage: action.symbol ?? "circle")
                }
            }
        }
        .contextMenu {
            ForEach(model.snapshot.row_actions ?? []) { action in
                Button(role: action.destructive == true ? .destructive : nil) {
                    post(.action, row: row.id, action: action.id)
                } label: {
                    Label(action.title, systemImage: action.symbol ?? "circle")
                }
            }
        }
    }

    private var swipeActions: [ListAction] {
        let ids = model.snapshot.swipe_actions ?? []
        let actions = model.snapshot.row_actions ?? []
        return ids.compactMap { id in actions.first { $0.id == id } }
    }

    private var title: some View {
        Text(attributedTitle)
            .fontWeight(isCurrent && row.parts == nil ? .semibold : .regular)
            .lineLimit(row.parts != nil ? 4 : 3)
    }

    private var attributedTitle: AttributedString {
        guard let parts = row.parts else { return AttributedString(row.text ?? "") }
        var result = AttributedString()
        for (index, part) in parts.enumerated() {
            var run = AttributedString(part)
            if index == 1 {
                run.inlinePresentationIntent = .stronglyEmphasized
            }
            result.append(run)
        }
        return result
    }

    @ViewBuilder
    private var disclosure: some View {
        if visible.hasChildren {
            let open = model.expanded.contains(row.id)
            Button {
                withAnimation(.snappy) { model.toggle(row.id) }
            } label: {
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(open ? "Collapse" : "Expand")
        } else {
            Color.clear.frame(width: 22, height: 1)
        }
    }
}

private extension View {
    @ViewBuilder
    func listSubtitle(_ subtitle: String?) -> some View {
        if #available(iOS 26.0, *), let subtitle, !subtitle.isEmpty {
            navigationSubtitle(subtitle)
        } else {
            self
        }
    }

    @ViewBuilder
    func listSearchable(_ enabled: Bool, text: Binding<String>) -> some View {
        if enabled {
            searchable(text: text, placement: .navigationBarDrawer(displayMode: .always))
        } else {
            self
        }
    }
}

// MARK: - Presentation

/// Tells the host when the sheet went away without it asking: a sheet it was
/// presented over (the main menu) was dismissed and took it along.
private final class ListHostingController: UIHostingController<NativeListView> {
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        NativeListHost.shared.sheetDisappeared()
    }
}

@MainActor
private final class NativeListHost: NSObject, UIAdaptivePresentationControllerDelegate {
    static let shared = NativeListHost()

    let model = NativeListModel()
    private var controller: ListHostingController?
    private var wantVisible = false
    private var transitioning = false
    private var shownKey: String?

    func apply(_ snapshot: ListSnapshot) {
        let key = snapshot.key ?? ""
        let reset = key != shownKey || controller?.presentingViewController == nil
        shownKey = key
        model.apply(snapshot, reset: reset)
        controller?.overrideUserInterfaceStyle = snapshot.dark == true ? .dark : .unspecified
    }

    func setVisible(_ visible: Bool) {
        wantVisible = visible
        reconcile()
    }

    func close() {
        shownKey = nil
        setVisible(false)
    }

    func select(_ id: Int) {
        if model.snapshot.stays_open != true {
            setVisible(false)
        }
        post(.select, row: id)
    }

    func dismissByUser() {
        setVisible(false)
        post(.dismissed)
    }

    func sheetDisappeared() {
        guard wantVisible, !transitioning else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.reconcile()
        }
    }

    /// Only called when the user swipes the sheet away.
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        wantVisible = false
        post(.dismissed)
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
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.reconcile()
            }
            return
        }
        let host = controller ?? makeController()
        host.modalPresentationStyle = .pageSheet
        if let sheet = host.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.selectedDetentIdentifier = .large
            sheet.prefersGrabberVisible = true
        }
        host.presentationController?.delegate = self
        transitioning = true
        presenter.present(host, animated: true, completion: done)
    }

    private func makeController() -> ListHostingController {
        let host = ListHostingController(rootView: NativeListView(model: model))
        host.overrideUserInterfaceStyle = model.snapshot.dark == true ? .dark : .unspecified
        controller = host
        return host
    }
}

// MARK: - C entry points

/// Shows the list, or updates the one on screen.
@_cdecl("ko_ios_list_show")
public func ko_ios_list_show(_ json: UnsafePointer<CChar>) {
    let data = Data(bytes: json, count: strlen(json))
    DispatchQueue.main.async {
        do {
            let snapshot = try JSONDecoder().decode(ListSnapshot.self, from: data)
            NativeListHost.shared.apply(snapshot)
        } catch {
            NSLog("ko_ios_list_show: bad snapshot: %@", String(describing: error))
        }
    }
}

@_cdecl("ko_ios_list_set_visible")
public func ko_ios_list_set_visible(_ visible: Bool) {
    DispatchQueue.main.async {
        NativeListHost.shared.setVisible(visible)
    }
}

@_cdecl("ko_ios_list_close")
public func ko_ios_list_close() {
    listQueue.withLock { $0.removeAll() }
    DispatchQueue.main.async {
        NativeListHost.shared.close()
    }
}

/// Returns the next event (0 when there's none) and fills in its row and action.
@_cdecl("ko_ios_list_poll")
public func ko_ios_list_poll(_ row: UnsafeMutablePointer<Int32>, _ action: UnsafeMutablePointer<Int32>) -> Int32 {
    let next = listQueue.withLock { queue -> QueuedEvent? in
        queue.isEmpty ? nil : queue.removeFirst()
    }
    guard let next else { return 0 }
    row.pointee = next.row
    action.pointee = next.action
    return next.event.rawValue
}
