//
// ScrollList.swift
//
// A list that scrolls, over the rows of one of KOReader's own, which has pages (see
// frontend/ui/widget/scrolllist.lua). It asks Lua for the covers in view; each
// comes back through ko_ios_scroll_list_cover.
//

import SwiftUI
import UIKit

private struct ScrollSnapshot: Decodable {
    struct Frame: Decodable, Equatable {
        var x: Double
        var y: Double
        var w: Double
        var h: Double
    }

    /// Another key is another list, which starts at its own place.
    var key: String
    /// In pixels, from the top left of what KOReader draws: the safe area's.
    var frame: Frame
    var rows: [ScrollRow]?
    var style: String
    var columns: Int?
    var scroll_to: Int?
    var dark: Bool
}

private struct ScrollRow: Decodable, Equatable, Identifiable {
    var id: String
    var text: String
    var author: String?
    var trailing: String?
    /// "up", "folder" or "book".
    var kind: String?
    var cover: Bool?
    var dim: Bool?
    var bold: Bool?
    var cloud: Bool?
}

private struct ScrollBook: Decodable {
    var id: String
    var title: String?
    var author: String?
    var percent: Double?
    var status: String?
}

/// What's known about one row's book. Each cell watches only its own.
@MainActor
@Observable
private final class ScrollSlot {
    var image: UIImage?
    var book: ScrollBook?
    /// It came since the list was last away.
    @ObservationIgnored var isCurrent = false

    var isWanted: Bool { image == nil || !isCurrent }
}

@MainActor
@Observable
private final class ScrollListModel {
    private(set) var key = ""
    private(set) var rows: [ScrollRow] = []
    private(set) var isGrid = false
    private(set) var columns = 3
    /// The row to go to, once.
    var target: String?

    /// The first row in view, last time the list was at rest.
    @ObservationIgnored private var place: String?
    @ObservationIgnored private var frame: ScrollSnapshot.Frame?
    @ObservationIgnored private var indexes: [String: Int] = [:]
    @ObservationIgnored private var slots: [String: ScrollSlot] = [:]
    /// The rows with a cover, the one that came longest ago first.
    @ObservationIgnored private var drawn: [String] = []
    /// The row of each cell in view. When a list replaces another, SwiftUI may have two
    /// cells for a row at first, and the one that stays isn't the last to be heard of.
    @ObservationIgnored private var cells: [UUID: String] = [:]
    private var visible: Set<String> { Set(cells.values) }
    @ObservationIgnored private var asking: Task<Void, Never>?

    private static let kept = 120

    func apply(_ snapshot: ScrollSnapshot) {
        let new = snapshot.rows ?? []
        if key != snapshot.key {
            key = snapshot.key
            place = nil
            frame = nil
        }
        if rows != new {
            rows = new
            indexes = Dictionary(new.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        isGrid = snapshot.style == "grid"
        columns = min(max(snapshot.columns ?? 3, 1), 12)
        if let frame, frame != snapshot.frame, let place, indexes[place] != nil {
            // Unfolded or turned: pages have another size then, but the list stays where it is.
            target = place
            postScreenEvent("scroll_list", "rest", ["index": indexes[place] ?? 0])
        } else if let index = snapshot.scroll_to, new.indices.contains(index) {
            target = new[index].id
            place = target
        }
        frame = snapshot.frame
        askSoon()
    }

    func slot(_ id: String) -> ScrollSlot {
        if let slot = slots[id] { return slot }
        let slot = ScrollSlot()
        slots[id] = slot
        return slot
    }

    func appeared(_ row: ScrollRow, cell: UUID) {
        cells[cell] = row.id
        if row.cover == true, slot(row.id).isWanted { askSoon() }
    }

    func disappeared(cell: UUID) { cells[cell] = nil }

    /// Once the list has settled for a moment, and for all it shows at once.
    func askSoon() {
        guard asking == nil else { return }
        asking = Task {
            try? await Task.sleep(for: .milliseconds(60))
            asking = nil
            let wanted = visible.compactMap { id -> (Int, String)? in
                guard let index = indexes[id], rows[index].cover == true, slot(id).isWanted else { return nil }
                return (index, id)
            }.sorted { $0.0 < $1.0 }
            guard !wanted.isEmpty else { return }
            postScreenEvent("scroll_list", "want", ["rows": wanted.map { ["index": $0.0, "id": $0.1] as [String: Any] }])
        }
    }

    /// Its first row in view, for where KOReader opens the list again.
    func rested() {
        guard let first = visible.compactMap({ indexes[$0] }).min() else { return }
        place = rows[first].id
        postScreenEvent("scroll_list", "rest", ["index": first])
    }

    func send(_ event: String, _ row: ScrollRow) {
        guard let index = indexes[row.id] else { return }
        postScreenEvent("scroll_list", event, ["index": index, "text": row.text])
    }

    func receive(_ book: ScrollBook, _ image: UIImage?) {
        let slot = slot(book.id)
        slot.book = book
        slot.isCurrent = true
        guard let image else { return }
        slot.image = image
        drawn.removeAll { $0 == book.id }
        drawn.append(book.id)
        guard drawn.count > Self.kept else { return }
        let visible = visible
        while drawn.count > Self.kept, let index = drawn.firstIndex(where: { !visible.contains($0) }) {
            slots[drawn.remove(at: index)]?.image = nil
        }
    }

    /// Books are read and edited while the list is away. What's in view stays until
    /// it's there anew: its cells hold on to their slots.
    func clear() {
        let visible = visible
        slots = slots.filter { visible.contains($0.key) }
        drawn.removeAll { !visible.contains($0) }
        for slot in slots.values { slot.isCurrent = false }
    }
}

// MARK: - Views

private struct ScrollListView: View {
    let model: ScrollListModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if model.isGrid {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .bottom),
                                             count: model.columns), spacing: 20) {
                        ForEach(model.rows) { row in
                            ScrollButton(row: row, model: model) { ScrollGridCell(row: row, slot: model.slot(row.id)) }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(model.rows) { row in
                            ScrollButton(row: row, model: model) { ScrollRowCell(row: row, slot: model.slot(row.id)) }
                        }
                    }
                }
            }
            .overlay {
                if model.rows.isEmpty { ContentUnavailableView("No Items", systemImage: "tray") }
            }
            .onScrollPhaseChange { _, phase in
                if phase == .idle { model.rested() }
            }
            .onChange(of: model.target, initial: true) { _, target in
                guard let target else { return }
                model.target = nil
                // A new list has nothing to scroll to until it's laid out.
                Task { proxy.scrollTo(target, anchor: .top) }
            }
        }
        // As wide as the title above it: its frame has the margins that matter.
        .ignoresSafeArea(.container, edges: .horizontal)
        // Another list starts over rather than turn into this one.
        .id(model.key)
        .background(Color(.systemBackground))
    }
}

private struct ScrollButton<Label: View>: View {
    let row: ScrollRow
    let model: ScrollListModel
    @ViewBuilder let label: Label
    /// A long press ends in a tap too.
    @State private var wasHeld = false
    @State private var cell = UUID()

    var body: some View {
        Button {
            if wasHeld { wasHeld = false } else { model.send("tap", row) }
        } label: {
            label.contentShape(.rect)
        }
        .buttonStyle(ScrollButtonStyle { wasHeld = false })
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in
            wasHeld = true
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            model.send("hold", row)
        })
        .opacity(row.dim == true ? 0.4 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "More Options") { model.send("hold", row) }
        .onAppear { model.appeared(row, cell: cell) }
        .onDisappear { model.disappeared(cell: cell) }
    }
}

/// Tells when a finger comes down, which is before any long press.
private struct ScrollButtonStyle: ButtonStyle {
    let onPress: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .onChange(of: configuration.isPressed) { _, isPressed in
                if isPressed { onPress() }
            }
    }
}

private struct ScrollGridCell: View {
    let row: ScrollRow
    let slot: ScrollSlot

    var body: some View {
        Color.clear
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay(alignment: .bottom) {
                if let image = slot.image {
                    ScrollCover(image: image, row: row, book: slot.book)
                } else {
                    placeholder
                }
            }
            .accessibilityLabel(row.text)
    }

    private var placeholder: some View {
        VStack(spacing: 8) {
            if let symbol = row.symbol { Image(systemName: symbol).font(.title2).foregroundStyle(.tint) }
            Text(slot.book?.title ?? row.text).font(.subheadline.weight(.semibold)).lineLimit(5)
            if let author = slot.book?.author ?? row.author {
                Text(author).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            if row.kind != "book", let trailing = row.trailing {
                symbols(in: trailing).font(.caption).foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 6))
    }
}

private struct ScrollCover: View {
    let image: UIImage
    let row: ScrollRow
    let book: ScrollBook?

    var body: some View {
        Image(uiImage: image).resizable().scaledToFit()
            .overlay(alignment: .bottom) {
                if let percent = book?.percent, percent > 0, book?.status != "complete" {
                    ProgressView(value: min(percent, 1)).padding(6).background(.black.opacity(0.55))
                }
            }
            .clipShape(.rect(cornerRadius: 4))
            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.primary.opacity(0.15), lineWidth: 0.5) }
            .overlay(alignment: .topTrailing) {
                if let badge {
                    Image(systemName: badge).font(.footnote.bold()).foregroundStyle(.white)
                        .padding(5).background(.black.opacity(0.6), in: .circle).padding(5)
                        .accessibilityLabel(badge == "checkmark" ? "Finished" : "Not downloaded")
                }
            }
    }

    private var badge: String? {
        if row.cloud == true { return "icloud.and.arrow.down" }
        return book?.status == "complete" ? "checkmark" : nil
    }
}

private struct ScrollRowCell: View {
    let row: ScrollRow
    let slot: ScrollSlot

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if row.cover == true {
                    Group {
                        if let image = slot.image {
                            Image(uiImage: image).resizable().scaledToFit().clipShape(.rect(cornerRadius: 3))
                        } else {
                            RoundedRectangle(cornerRadius: 3).fill(Color(.secondarySystemBackground))
                        }
                    }
                    .frame(width: 48, height: 72)
                    .accessibilityHidden(true)
                } else if let symbol = row.symbol {
                    Image(systemName: symbol).foregroundStyle(.tint).frame(width: 28).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(slot.book?.title ?? row.text)
                        .fontWeight(row.bold == true ? .semibold : .regular).lineLimit(3)
                    if let author = slot.book?.author ?? row.author {
                        Text(author).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if row.cloud == true {
                    Image(systemName: "icloud.and.arrow.down").foregroundStyle(.secondary)
                        .accessibilityLabel("Not downloaded")
                }
                if let trailing = row.trailing {
                    symbols(in: trailing).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 48)
            Divider().padding(.leading, 16)
        }
    }
}

extension ScrollRow {
    fileprivate var symbol: String? {
        switch kind {
        case "up": "arrow.turn.left.up"
        case "folder": "folder"
        default: nil
        }
    }
}

/// KOReader has its icons for folders and files in its own font.
private func symbols(in text: String) -> Text {
    var result = Text(verbatim: "")
    var plain = ""
    for scalar in text.unicodeScalars {
        let symbol: String? = switch scalar.value {
        case 0xF114: "folder"
        case 0xF016: "doc"
        case 0xF441: "magnifyingglass"
        default: nil
        }
        if let symbol {
            result = Text("\(result)\(Text(verbatim: plain))\(Image(systemName: symbol))")
            plain = ""
        } else if !(0xE000...0xF8FF).contains(scalar.value) {
            plain.unicodeScalars.append(scalar)
        }
    }
    return Text("\(result)\(Text(verbatim: plain))")
}

// MARK: - Over KOReader's view

@MainActor
private final class ScrollListHost {
    static let shared = ScrollListHost()
    let model = ScrollListModel()
    private var controller: UIHostingController<ScrollListView>?
    private var container: TouchSinkView?
    private var frame: ScrollSnapshot.Frame?
    private var isVisible = false

    func show(_ snapshot: ScrollSnapshot) {
        frame = snapshot.frame
        model.apply(snapshot)
        guard let view = install() else { return }
        controller?.overrideUserInterfaceStyle = snapshot.dark ? .dark : .light
        place(view)
        reveal()
    }

    func setVisible(_ visible: Bool) {
        isVisible = visible
        if visible { reveal() } else {
            container?.isHidden = true
            frame = nil
            model.clear()
        }
    }

    /// Not before it has its rows and its place.
    private func reveal() {
        guard isVisible, frame != nil, let view = container else { return }
        view.isHidden = false
    }

    private func install() -> UIView? {
        if let container, container.superview != nil { return container }
        guard let root = ko_ios_main_window()?.rootViewController else { return nil }
        let host = UIHostingController(rootView: ScrollListView(model: model))
        // What the list doesn't take isn't for the rows below either.
        let sink = TouchSinkView()
        sink.isHidden = true
        host.view.backgroundColor = .systemBackground
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        root.addChild(host)
        sink.addSubview(host.view)
        // Under the library, the bars and whatever else is up already.
        root.view.insertSubview(sink, at: 0)
        host.didMove(toParent: root)
        controller = host
        container = sink
        return sink
    }

    private func place(_ view: UIView) {
        guard let frame, let window = ko_ios_main_window(), let bounds = view.superview?.bounds else { return }
        let scale = window.screen.nativeScale
        // KOReader's own margins, which on the Duo aren't those of iOS.
        var top: Int32 = 0, right: Int32 = 0, bottom: Int32 = 0, left: Int32 = 0
        ko_ios_get_safe_area_pixels(&top, &right, &bottom, &left)
        var rect = CGRect(x: (Double(left) + frame.x) / scale, y: (Double(top) + frame.y) / scale,
                          width: frame.w / scale, height: frame.h / scale)
        // One that ends where KOReader's drawing does goes on to the screen's end:
        // what scrolls there can still be scrolled up.
        if rect.maxY >= bounds.maxY - Double(bottom) / scale - 2 { rect.size.height = bounds.maxY - rect.minY }
        view.frame = rect
    }
}

// MARK: - C entry points for Lua

@_cdecl("ko_ios_scroll_list_show")
public func ko_ios_scroll_list_show(_ json: UnsafePointer<CChar>) {
    let data = Data(bytes: json, count: strlen(json))
    MainActor.assumeIsolated {
        do {
            ScrollListHost.shared.show(try JSONDecoder().decode(ScrollSnapshot.self, from: data))
        } catch {
            NSLog("ko_ios_scroll_list_show: %@", String(describing: error))
        }
    }
}

/// The rows are the same, but a cover that was missing may be there now.
@_cdecl("ko_ios_scroll_list_refresh")
public func ko_ios_scroll_list_refresh() {
    MainActor.assumeIsolated { ScrollListHost.shared.model.askSoon() }
}

@_cdecl("ko_ios_scroll_list_set_visible")
public func ko_ios_scroll_list_set_visible(_ visible: Bool) {
    MainActor.assumeIsolated { ScrollListHost.shared.setVisible(visible) }
}

/// `data` is nil for a book without a cover.
@_cdecl("ko_ios_scroll_list_cover")
public func ko_ios_scroll_list_cover(_ json: UnsafePointer<CChar>, _ data: UnsafePointer<UInt8>?, _ width: Int32,
                                     _ height: Int32, _ stride: Int32) {
    guard let book = try? JSONDecoder().decode(ScrollBook.self, from: Data(bytes: json, count: strlen(json))) else { return }
    var picture: UIImage?
    if let data, width > 0, height > 0, stride >= width * 4 {
        let bytes = Data(bytes: data, count: Int(stride) * Int(height))
        if let provider = CGDataProvider(data: bytes as CFData),
           let image = CGImage(width: Int(width), height: Int(height), bitsPerComponent: 8, bitsPerPixel: 32,
                               bytesPerRow: Int(stride), space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
            picture = UIImage(cgImage: image)
        }
    }
    MainActor.assumeIsolated { ScrollListHost.shared.model.receive(book, picture) }
}
