//
// PagesScreen.swift
//
// All pages of the open book as small pictures, by chapter (see
// frontend/apps/reader/modules/readernativepages.lua). The grid asks Lua for the
// pages in view; each comes back through ko_ios_page_thumbnail.
//

import SwiftUI
import UIKit

private struct PagesSnapshot: Decodable {
    struct Chapter: Decodable {
        var title: String
        var page: Int
    }

    var page: Int
    var pages: Int
    /// Width by height of a page.
    var aspect: Double
    var chapters: [Chapter]?
    var bookmarks: [Int]?
    var highlights: [Int]?
}

private struct PageSection: Identifiable {
    var title: String?
    var pages: ClosedRange<Int>
    /// Not a number: the grid scrolls to pages by theirs.
    var id: String { "section\(pages.lowerBound)" }
}

/// One page's picture. Each cell watches only its own.
@MainActor
@Observable
private final class PageSlot {
    var image: UIImage?
}

@MainActor
@Observable
private final class PagesModel {
    private(set) var page = 1
    private(set) var aspect = 0.7
    private(set) var sections: [PageSection] = []
    private(set) var bookmarks: Set<Int> = []
    private(set) var highlights: Set<Int> = []

    @ObservationIgnored private var slots: [Int: PageSlot] = [:]
    /// The pages with a picture, the one shown longest ago first.
    @ObservationIgnored private var drawn: [Int] = []
    @ObservationIgnored private var visible: Set<Int> = []
    @ObservationIgnored private var isAsking = false
    @ObservationIgnored var pixels = CGSize(width: 300, height: 400)

    private static let kept = 150

    func apply(_ snapshot: PagesSnapshot) {
        // The page's look may have changed, as with night mode.
        slots.values.forEach { $0.image = nil }
        drawn = []
        if !visible.isEmpty { askSoon() }
        page = snapshot.page
        aspect = min(max(snapshot.aspect, 0.3), 3)
        bookmarks = Set(snapshot.bookmarks ?? [])
        highlights = Set(snapshot.highlights ?? [])
        let last = max(snapshot.pages, 1)
        let chapters = (snapshot.chapters ?? []).filter { (1...last).contains($0.page) }
        var sections: [PageSection] = []
        if let first = chapters.first?.page, first > 1 {
            sections.append(PageSection(title: nil, pages: 1...(first - 1)))
        }
        for (index, chapter) in chapters.enumerated() {
            let end = index + 1 < chapters.count ? chapters[index + 1].page - 1 : last
            sections.append(PageSection(title: chapter.title, pages: chapter.page...max(end, chapter.page)))
        }
        self.sections = sections.isEmpty ? [PageSection(title: nil, pages: 1...last)] : sections
    }

    func slot(_ page: Int) -> PageSlot {
        if let slot = slots[page] { return slot }
        let slot = PageSlot()
        slots[page] = slot
        return slot
    }

    func appeared(_ page: Int) {
        visible.insert(page)
        if slot(page).image == nil { askSoon() }
    }

    func disappeared(_ page: Int) {
        visible.remove(page)
    }

    /// Once the grid has settled for a moment, and for all it shows at once.
    private func askSoon() {
        guard !isAsking else { return }
        isAsking = true
        Task {
            try? await Task.sleep(for: .milliseconds(60))
            isAsking = false
            let wanted = visible.filter { slot($0).image == nil }.sorted()
            guard !wanted.isEmpty else { return }
            postScreenEvent("pages", "want", [
                "pages": wanted, "width": Int(pixels.width), "height": Int(pixels.height),
            ])
        }
    }

    func receive(_ image: UIImage, for page: Int) {
        slot(page).image = image
        drawn.removeAll { $0 == page }
        drawn.append(page)
        while drawn.count > Self.kept, let index = drawn.firstIndex(where: { !visible.contains($0) }) {
            slots[drawn.remove(at: index)]?.image = nil
        }
    }

    func clear() {
        slots = [:]
        drawn = []
        visible = []
    }
}

@MainActor
final class PagesScreen: NativeScreen {
    static let shared = PagesScreen()
    let name = "pages"
    private let model = PagesModel()
    var style: NativeScreenStyle { .sheet(detents: [.large()], undimmed: false) }

    func apply(_ data: Data) throws {
        model.apply(try JSONDecoder().decode(PagesSnapshot.self, from: data))
    }

    func makeView() -> AnyView { AnyView(PagesView(model: model)) }

    fileprivate func receive(_ image: UIImage, for page: Int) { model.receive(image, for: page) }
}

private struct PagesView: View {
    let model: PagesModel
    @Environment(\.displayScale) private var displayScale

    /// A landscape page needs more width to be told apart.
    private var cellWidth: CGFloat { model.aspect > 1 ? 160 : 104 }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: cellWidth), spacing: 14, alignment: .top)],
                              alignment: .leading, spacing: 14) {
                        ForEach(model.sections) { section in
                            Section {
                                ForEach(section.pages, id: \.self) { page in
                                    PageCell(page: page, model: model, slot: model.slot(page))
                                }
                            } header: {
                                if let title = section.title {
                                    Text(title)
                                        .font(.headline)
                                        .lineLimit(2)
                                        .padding(.top, 10)
                                        .accessibilityAddTraits(.isHeader)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
                }
                .onAppear {
                    // Up to half again as wide as the least, so that none is blurred.
                    let width = cellWidth * 1.5 * displayScale
                    model.pixels = CGSize(width: width, height: width / model.aspect)
                    // The grid has nothing to scroll to until it's laid out.
                    Task { proxy.scrollTo(model.page, anchor: .center) }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", systemImage: "xmark") { NativeScreens.host("pages")?.dismissByUser() }
                    }
                    if model.sections.count > 1 {
                        ToolbarItem(placement: .primaryAction) {
                            Menu("Chapters", systemImage: "list.bullet") {
                                ForEach(model.sections) { section in
                                    Button(section.title ?? "Start") {
                                        proxy.scrollTo(section.pages.lowerBound, anchor: .top)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Pages")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onDisappear { model.clear() }
    }
}

private struct PageCell: View {
    let page: Int
    let model: PagesModel
    let slot: PageSlot

    private var isCurrent: Bool { page == model.page }

    var body: some View {
        Button {
            postScreenEvent("pages", "goto", ["page": page])
        } label: {
            VStack(spacing: 6) {
                picture
                HStack(spacing: 4) {
                    Text(page, format: .number.grouping(.never))
                        .fontWeight(isCurrent ? .semibold : .regular)
                        .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    if model.bookmarks.contains(page) {
                        Image(systemName: "bookmark.fill").foregroundStyle(.red)
                    }
                    if model.highlights.contains(page) {
                        Image(systemName: "highlighter").foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .monospacedDigit()
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .onAppear { model.appeared(page) }
        .onDisappear { model.disappeared(page) }
    }

    private var picture: some View {
        Color(.secondarySystemFill)
            .aspectRatio(model.aspect, contentMode: .fit)
            .overlay {
                if let image = slot.image {
                    Image(uiImage: image).resizable().scaledToFit()
                }
            }
            .clipShape(.rect(cornerRadius: 4))
            .overlay {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator), lineWidth: isCurrent ? 3 : 1)
            }
    }

    private var label: String {
        var parts = ["Page \(page)"]
        if isCurrent { parts.append("current page") }
        if model.bookmarks.contains(page) { parts.append("bookmarked") }
        if model.highlights.contains(page) { parts.append("has highlights") }
        return parts.joined(separator: ", ")
    }
}

/// Takes a page's picture, which is copied: RGBA, with nothing in the alpha.
@_cdecl("ko_ios_page_thumbnail")
public func ko_ios_page_thumbnail(_ page: Int32, _ data: UnsafePointer<UInt8>, _ width: Int32, _ height: Int32, _ stride: Int32) {
    let bytes = Data(bytes: data, count: Int(stride) * Int(height))
    guard width > 0, height > 0, let provider = CGDataProvider(data: bytes as CFData),
          let image = CGImage(width: Int(width), height: Int(height), bitsPerComponent: 8, bitsPerPixel: 32,
                              bytesPerRow: Int(stride), space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                              provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return }
    let picture = UIImage(cgImage: image)
    DispatchQueue.main.async { PagesScreen.shared.receive(picture, for: Int(page)) }
}
