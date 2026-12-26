//
// LibraryScreen.swift
//
// The library, the app's home screen (see frontend/apps/filemanager/nativelibrary.lua).
// It covers KOReader's file browser. Lua sends every book once and then the ones
// that change; covers are image files Lua keeps in its cache folder.
//

import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Snapshot

struct LibraryBook: Decodable, Identifiable, Hashable {
    enum Status: String, Decodable { case new, reading, complete, abandoned }

    let path: String
    var title: String
    var authors: [String]?
    var series: String?
    var series_index: Double?
    var genres: [String]?
    var folder: String?
    var status: Status
    var percent: Double?
    var rating: Int?
    var pages: Int?
    var notes: Bool?
    var added: Double
    var opened: Double?
    var format: String
    var cover: String?
    /// Another device that has read further.
    var device: String?
    /// cloud (here too), up, down, waiting, only (not here), or nil
    var cloud: String?

    var isHere: Bool { cloud != "only" && !path.hasPrefix("cloud:") }
    var id: String { path }
    var author: String? { authors?.joined(separator: ", ") }
    var seriesLabel: String? {
        guard let series else { return nil }
        guard let series_index else { return series }
        return "\(series) \(series_index.formatted(.number.precision(.fractionLength(0...1))))"
    }
    var progress: Double { min(max(percent ?? 0, 0), 1) }
    var progressLabel: String {
        progress < 0.01 ? "Just started" : progress.formatted(.percent.precision(.fractionLength(0)))
    }
    /// Without the article, so "The Harbour" sorts under H.
    var sortTitle: String {
        for article in ["The ", "A ", "An "] where title.hasPrefix(article) {
            return String(title.dropFirst(article.count))
        }
        return title
    }
}

extension [LibraryBook] {
    /// Sorted by a key worked out once for each book, not for every two books compared. Books with equal keys keep their order.
    func sorted<Key>(on key: (LibraryBook) -> Key, _ inOrder: (Key, Key) -> Bool) -> [LibraryBook] {
        let keys = map(key)
        return indices.sorted { inOrder(keys[$0], keys[$1]) }.map { self[$0] }
    }

    func sortedByTitle() -> [LibraryBook] {
        sorted(on: \.sortTitle) { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

struct LibraryCollection: Decodable, Identifiable, Hashable {
    let name: String
    let title: String
    var files: [String]?
    var fixed: Bool?
    var id: String { name }
    /// Filled by itself, from what calibre put on this device.
    var isAutomatic: Bool { name == "calibre:" }
}

struct LibraryDetail: Decodable, Equatable {
    let path: String
    /// The book itself, whatever its file is called, and its number.
    var id: String?
    var isbn: String?
    var description: String?
    var language: String?
    var size: Double?
    var file: String?
    var review: String?
    var highlights: Int?
    var notes: Int?
    var collections: [String]?
    /// The details as text, by KOReader's names for them.
    var edit: [String: String]?
    var edited: Bool?
    var custom_cover: Bool?
    var can_reset: Bool?
    /// Its place and highlights are kept in iCloud.
    var synced: Bool?
}

/// A list that leaves out what it can't decode, so one odd book doesn't hide
/// the others.
private struct Lossy<Element: Decodable>: Decodable {
    private struct Item: Decodable {
        let value: Element?
        init(from decoder: Decoder) throws { value = try? Element(from: decoder) }
    }
    let values: [Element]
    init(from decoder: Decoder) throws {
        values = try [Item](from: decoder).compactMap(\.value)
    }
}

private struct LibrarySnapshot: Decodable {
    var books_dir: String?
    /// File extensions KOReader opens as books.
    var formats: [String]?
    var books: Lossy<LibraryBook>?
    var changed: Lossy<LibraryBook>?
    var is_empty: Bool?
    var collections: [LibraryCollection]?
    /// Books whose metadata and cover are still to be read.
    var left: Int?
    var loading: Bool?
    var detail: LibraryDetail?
    var cloud_library: Bool?
    var reading: ReadingToday?
    /// Today's highlights have been gone over.
    var reviewed: Bool?
}

/// Today's reading, for the goal on Home.
struct ReadingToday: Decodable {
    var goal: Int
    var seconds: Double
    var streak: Int
}

// MARK: - Model

/// A named group of books.
struct Shelf: Identifiable, Hashable {
    enum Kind: String, CaseIterable, Identifiable {
        case series, author, genre, collection, folder
        var id: String { rawValue }
        var title: String {
            switch self {
            case .series: "Series"
            case .author: "Authors"
            case .genre: "Genres"
            case .collection: "Collections"
            case .folder: "Folders"
            }
        }
        var symbol: String {
            switch self {
            case .series: "books.vertical"
            case .author: "person"
            case .genre: "theatermasks"
            case .collection: "bookmark"
            case .folder: "folder"
            }
        }
    }
    struct Ref: Hashable {
        let kind: Kind
        let name: String
    }
    let ref: Ref
    let title: String
    let books: [LibraryBook]
    var id: Ref { ref }
}

@MainActor
@Observable
final class LibraryModel {
    private(set) var books: [LibraryBook] = []
    private(set) var byPath: [String: LibraryBook] = [:]
    private(set) var collections: [LibraryCollection] = []
    private(set) var shelves: [Shelf.Kind: [Shelf]] = [:]
    private(set) var reading: [LibraryBook] = []
    private(set) var recentlyAdded: [LibraryBook] = []
    /// The next unread book of each series with a finished one.
    private(set) var upNext: [LibraryBook] = []
    private(set) var detail: LibraryDetail?
    private(set) var booksFolder: URL?
    private(set) var formats: Set<String> = []
    private(set) var left = 0
    private(set) var loading = true
    private(set) var syncsBooks = false
    private(set) var today: ReadingToday?
    private(set) var reviewed = false
    private(set) var hasNotes = false
    /// Siri and Spotlight have what's in `byPath`.
    private var isIndexed = false
    /// The book Lua is opening, until its first page is up.
    var opening: String?

    fileprivate func apply(_ next: LibrarySnapshot) {
        loading = next.loading ?? false
        left = next.left ?? 0
        syncsBooks = next.cloud_library ?? false
        today = next.reading
        reviewed = next.reviewed ?? false
        booksFolder = next.books_dir.map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let formats = next.formats { self.formats = Set(formats.map { $0.lowercased() }) }
        if detail != next.detail { detail = next.detail }
        var changed = false
        if let books = next.books?.values {
            byPath = Dictionary(books.map { ($0.path, $0) }, uniquingKeysWith: { $1 })
            changed = true
        } else if next.is_empty == true {
            byPath = [:]
            changed = true
        }
        for book in next.changed?.values ?? [] where byPath[book.path] != book {
            byPath[book.path] = book
            changed = true
        }
        let nextCollections = next.collections ?? []
        if collections != nextCollections {
            collections = nextCollections
            changed = true
        }
        if changed { regroup() }
        isIndexed = isIndexed && !changed
        if !isIndexed, !loading {
            isIndexed = true
            BookIndex.update(Array(byPath.values))
        }
        opening = nil
        if !loading { WidgetFeed.update(reading: reading, today: today) }
    }

    private func regroup() {
        // From the order they were in: only new and renamed books move, and two with the same title don't swap.
        var added = byPath
        books = (books.compactMap { added.removeValue(forKey: $0.path) } + added.values.sorted { $0.path < $1.path }).sortedByTitle()
        reading = books
            .filter { $0.opened != nil && $0.status != .complete && $0.status != .abandoned }
            .sorted { ($0.opened ?? 0) > ($1.opened ?? 0) }
        hasNotes = books.contains { $0.notes == true }
        recentlyAdded = Array(books.sorted { $0.added > $1.added }.prefix(20))

        let bySeriesOrder: (LibraryBook, LibraryBook) -> Bool = {
            ($0.series_index ?? .infinity) < ($1.series_index ?? .infinity)
        }
        shelves[.series] = group(.series) { $0.series.map { [$0] } ?? [] }.map {
            Shelf(ref: $0.ref, title: $0.title, books: $0.books.sorted(by: bySeriesOrder))
        }
        shelves[.author] = group(.author) { $0.authors ?? [] }
        shelves[.genre] = group(.genre) { $0.genres ?? [] }
        shelves[.folder] = group(.folder) { $0.folder.map { [$0] } ?? [] }
        shelves[.collection] = collections.map { collection in
            Shelf(ref: .init(kind: .collection, name: collection.name), title: collection.title,
                  books: (collection.files ?? []).compactMap { byPath[$0] })
        }
        upNext = (shelves[.series] ?? []).compactMap { shelf in
            guard let last = shelf.books.lastIndex(where: { $0.status == .complete }),
                  shelf.books.indices.contains(last + 1) else { return nil }
            let next = shelf.books[last + 1]
            return next.status == .new ? next : nil
        }
    }

    private func group(_ kind: Shelf.Kind, by names: (LibraryBook) -> [String]) -> [Shelf] {
        var groups: [String: [LibraryBook]] = [:]
        for book in books {
            for name in names(book) { groups[name, default: []].append(book) }
        }
        return groups
            .map { Shelf(ref: .init(kind: kind, name: $0.key), title: $0.key, books: $0.value) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func shelf(_ ref: Shelf.Ref) -> Shelf? {
        shelves[ref.kind]?.first { $0.ref == ref }
    }

    func search(_ text: String) -> [LibraryBook] {
        let words = text.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }
        return books.filter { book in
            let fields = [book.title, book.author, book.series, book.genres?.joined(separator: " ")]
                .compactMap { $0 }.joined(separator: " ")
            return words.allSatisfy { fields.localizedStandardContains($0) }
        }
    }

    // What the user did, for Lua

    func open(_ book: LibraryBook) {
        guard opening == nil else { return }
        // A book in iCloud downloads first, with the library still in use.
        if book.isHere { opening = book.path }
        send("open", ["path": book.path])
    }

    /// A book that may not have come up in the library yet.
    func open(path: String) {
        if let book = byPath[path] { return open(book) }
        guard opening == nil else { return }
        send("open", ["path": path])
    }

    func send(_ event: String, _ values: [String: Any] = [:]) {
        postScreenEvent("library", event, values)
    }

    /// Copies picked files next to the other books.
    func add(_ urls: [URL]) async -> String? {
        guard let folder = booksFolder else { return nil }
        let formats = formats
        let failed = await Task.detached { () -> [String] in
            urls.compactMap { url in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    try copyBook(url, into: folder, formats: formats)
                    return nil
                } catch {
                    return "\(url.lastPathComponent): \(error.localizedDescription)"
                }
            }
        }.value
        send("imported")
        return failed.isEmpty ? nil : failed.joined(separator: "\n")
    }
}

struct NotABook: LocalizedError {
    var errorDescription: String? { "KOReader can’t read this kind of file." }
}

/// Copies a book into a folder, under a new name if another file has its own.
/// Anything KOReader doesn't open as a book is refused.
@discardableResult
func copyBook(_ source: URL, into folder: URL, formats: Set<String>) throws -> URL {
    let files = FileManager.default
    guard formats.contains(source.pathExtension.lowercased()), !source.lastPathComponent.hasPrefix(".") else {
        throw NotABook()
    }
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    var target = folder.appendingPathComponent(source.lastPathComponent)
    let name = source.deletingPathExtension().lastPathComponent
    var number = 2
    while files.fileExists(atPath: target.path) {
        if files.contentsEqual(atPath: target.path, andPath: source.path) { return target }
        target = folder.appendingPathComponent("\(name) \(number)").appendingPathExtension(source.pathExtension)
        number += 1
    }
    var coordinationError: NSError?
    var copyError: Error?
    // Also downloads a file that's only in iCloud.
    NSFileCoordinator().coordinate(readingItemAt: source, error: &coordinationError) { url in
        do { try files.copyItem(at: url, to: target) } catch { copyError = error }
    }
    if let error = coordinationError ?? copyError { throw error }
    return target
}

@MainActor
final class LibraryScreen: NativeScreen {
    static let shared = LibraryScreen()
    let name = "library"
    let model = LibraryModel()
    var style: NativeScreenStyle { .cover }

    func apply(_ data: Data) throws {
        model.apply(try JSONDecoder().decode(LibrarySnapshot.self, from: data))
    }

    func makeView() -> AnyView {
        AnyView(LibraryView(model: model))
    }
}

// MARK: - Covers

private final class CoverCache {
    static let shared = CoverCache()
    private let images = NSCache<NSString, UIImage>()

    init() { images.totalCostLimit = 96 * 1024 * 1024 }

    private func key(_ path: String, _ pixels: Int) -> NSString { "\(path)@\(pixels)" as NSString }

    func cached(_ path: String, pixels: Int) -> UIImage? { images.object(forKey: key(path, pixels)) }

    func load(_ path: String, pixels: Int) async -> UIImage? {
        if let image = cached(path, pixels: pixels) { return image }
        let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: pixels,
                  ] as CFDictionary) else { return nil }
            return UIImage(cgImage: image)
        }.value
        if let image {
            images.setObject(image, forKey: key(path, pixels),
                             cost: Int(image.size.width * image.size.height * 4))
        }
        return image
    }
}

/// A book's cover at a given width, or its title on cloth if it has none.
struct CoverView: View {
    let book: LibraryBook
    let width: CGFloat

    var body: some View { CoverImage(path: book.cover, title: book.title, author: book.author, width: width) }
}

struct CoverImage: View {
    let path: String?
    let title: String
    var author: String?
    let width: CGFloat
    @Environment(\.displayScale) private var scale
    @State private var image: UIImage?

    private var height: CGFloat { (width * 1.5).rounded() }
    private var pixels: Int { Int(height * scale) }

    var body: some View {
        Group {
            if let image = image ?? path.flatMap({ CoverCache.shared.cached($0, pixels: pixels) }) {
                Image(uiImage: image).resizable().scaledToFit()
                    .clipShape(.rect(cornerRadius: 4))
                    .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5) }
            } else {
                placeholder
            }
        }
        .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
        .frame(width: width, height: height, alignment: .bottom)
        // Again when it's shown larger, as after unfolding.
        .task(id: "\(path ?? "")@\(pixels)") {
            guard let cover = path else {
                image = nil
                return
            }
            image = await CoverCache.shared.load(cover, pixels: pixels)
        }
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: width * 0.115, weight: .semibold, design: .serif))
                .lineLimit(5)
            Spacer(minLength: 0)
            if let author = author {
                Text(author).font(.system(size: width * 0.085)).lineLimit(2).opacity(0.8)
            }
        }
        .foregroundStyle(.white)
        .padding(width * 0.1)
        .frame(width: width, height: height, alignment: .topLeading)
        .background(cloth, in: .rect(cornerRadius: 4))
    }

    /// The same muted color for a book every time.
    private var cloth: Color {
        let sum = title.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return Color(hue: Double(sum % 360) / 360, saturation: 0.32, brightness: 0.42)
    }
}

// MARK: - Root

private enum LibrarySection: Hashable {
    case home, all, search
    case shelves
    case kind(Shelf.Kind)
    case shelf(Shelf.Ref)
    case catalog(CatalogRef)
}

struct LibraryView: View {
    @Bindable var model: LibraryModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var section: LibrarySection = .home
    @State private var actions = LibraryActions()
    @State private var importError: String?

    var body: some View {
        Group {
            if sizeClass == .regular { sidebar } else { tabs }
        }
        .environment(model)
        .environment(actions)
        .overlay { openingOverlay }
        .sheet(item: $actions.shown) { BookCard(path: $0.path).environment(model) }
        .sheet(isPresented: $actions.showsHardcover) { HardcoverSettingsView() }
        .modifier(CatalogSheets(actions: actions.catalogs))
        .onChange(of: CatalogModel.shared.servers) { _, servers in
            // The one on screen was changed or deleted.
            if case .catalog(let ref) = section, !servers.contains(ref.server) { section = .home }
        }
        .sheet(item: $actions.toEdit) { EditDetailsView(book: $0).environment(model) }
        .confirmationDialog(
            "Delete “\(actions.toDelete?.title ?? "")”?",
            isPresented: .init(get: { actions.toDelete != nil }, set: { if !$0 { actions.toDelete = nil } }),
            titleVisibility: .visible, presenting: actions.toDelete
        ) { book in
            DeleteButtons(book: book).environment(model)
        } message: { book in
            Text(deleteMessage(book))
        }
        .fileImporter(isPresented: $actions.isImporting, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task { importError = await model.add(urls) }
        }
        .alert("Some Books Weren’t Added", isPresented: .init(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button("OK") {}
        } message: {
            Text(importError ?? "")
        }
        .alert("New Collection", isPresented: .init(get: { actions.naming != nil }, set: { if !$0 { actions.naming = nil } }),
               presenting: actions.naming) { target in
            TextField("Name", text: $actions.newName)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                if let book = target.book {
                    model.send("collect", ["path": book.path, "collection": actions.newName, "on": true])
                } else {
                    model.send("add_collection", ["name": actions.newName])
                }
            }
            .disabled(actions.newName.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    // Narrow: tabs

    private var tabs: some View {
        TabView(selection: tabSelection) {
            Tab("Home", systemImage: "house", value: LibrarySection.home) {
                LibraryStack { HomeView() }
            }
            Tab("Books", systemImage: "books.vertical", value: LibrarySection.all) {
                LibraryStack { BooksView(title: "Books", source: .all) }
            }
            Tab("Shelves", systemImage: "square.stack", value: LibrarySection.shelves) {
                LibraryStack { ShelfKindsView() }
            }
            Tab("Search", systemImage: "magnifyingglass", value: LibrarySection.search, role: .search) {
                LibraryStack { SearchView() }
            }
        }
    }

    /// The sidebar's finer sections all live in the Shelves tab.
    private var tabSelection: Binding<LibrarySection> {
        Binding {
            switch section {
            case .kind, .shelf, .catalog: .shelves
            default: section
            }
        } set: { section = $0 }
    }

    // Wide: a sidebar

    private var sidebar: some View {
        NavigationSplitView {
            List(selection: Binding<LibrarySection?> {
                section == .shelves ? .kind(.series) : section
            } set: { if let next = $0 { section = next } }) {
                Label("Home", systemImage: "house").tag(LibrarySection.home)
                Label("Books", systemImage: "books.vertical").tag(LibrarySection.all)
                Label("Search", systemImage: "magnifyingglass").tag(LibrarySection.search)
                Section("Shelves") {
                    ForEach(Shelf.Kind.allCases.filter { $0 != .collection }) { kind in
                        Label(kind.title, systemImage: kind.symbol).tag(LibrarySection.kind(kind))
                            .badge(model.shelves[kind]?.count ?? 0)
                    }
                }
                Section("Collections") {
                    ForEach(model.shelves[.collection] ?? []) { shelf in
                        Label(shelf.title, systemImage: "bookmark").tag(LibrarySection.shelf(shelf.ref))
                            .badge(shelf.books.count)
                    }
                    Button("New Collection", systemImage: "plus") { actions.newCollection(nil) }
                }
                CatalogsSection(actions: actions.catalogs) { server in
                    Label(server.title, systemImage: "globe").tag(LibrarySection.catalog(CatalogRef(server)))
                }
            }
            .navigationTitle("Library")
        } detail: {
            LibraryStack {
                switch section {
                case .home: HomeView()
                case .all: BooksView(title: "Books", source: .all)
                case .search: SearchView()
                case .shelves: ShelvesView(kind: .series)
                case .kind(let kind): ShelvesView(kind: kind)
                case .shelf(let ref): BooksView(title: model.shelf(ref)?.title ?? ref.name, source: .shelf(ref))
                case .catalog(let ref): CatalogPageView(ref: ref)
                }
            }
            .id(section)
        }
        .navigationSplitViewStyle(.balanced)
    }

    @ViewBuilder private var openingOverlay: some View {
        if let path = model.opening, let book = model.byPath[path] {
            ZStack {
                Rectangle().fill(.background).ignoresSafeArea()
                VStack(spacing: 20) {
                    CoverView(book: book, width: 160)
                    ProgressView()
                }
            }
            .transition(.opacity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Opening \(book.title)")
        }
    }
}

private struct LibraryStack<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        NavigationStack {
            content
                .navigationDestination(for: Shelf.Ref.self) { ref in
                    ShelfDestination(ref: ref)
                }
                .navigationDestination(for: Shelf.Kind.self) { ShelvesView(kind: $0) }
                .navigationDestination(for: CatalogRef.self) { CatalogPageView(ref: $0) }
                .navigationDestination(for: CatalogEntry.self) { CatalogBookView(entry: $0) }
        }
    }
}

private struct ShelfDestination: View {
    let ref: Shelf.Ref
    @Environment(LibraryModel.self) private var model
    var body: some View {
        BooksView(title: model.shelf(ref)?.title ?? ref.name, source: .shelf(ref))
    }
}

// MARK: - Actions shared by every view

/// What the root view has open over the library. One object rather than closures,
/// which would draw every cover again each time the root changes.
@MainActor
@Observable
final class LibraryActions {
    struct NewCollection { var book: LibraryBook? }

    var shown: LibraryBook?
    var toDelete: LibraryBook?
    var toEdit: LibraryBook?
    var isImporting = false
    var showsHardcover = false
    let catalogs = CatalogActions()
    var naming: NewCollection?
    var newName = ""

    func show(_ book: LibraryBook) { shown = book }
    func delete(_ book: LibraryBook) { toDelete = book }
    func edit(_ book: LibraryBook) { toEdit = book }
    func add() { isImporting = true }
    func newCollection(_ book: LibraryBook?) {
        newName = ""
        naming = NewCollection(book: book)
    }
}

private struct BookMenu: View {
    let book: LibraryBook
    @Environment(LibraryModel.self) private var model
    @Environment(LibraryActions.self) private var actions

    var body: some View {
        Button("Read", systemImage: "book") { model.open(book) }
        Button("Details", systemImage: "info.circle") { actions.show(book) }
        if book.isHere {
            Divider()
            StatusButtons(book: book)
            CollectionMenu(book: book) { actions.newCollection(book) }
            Divider()
            Button("Edit Details…", systemImage: "pencil") { actions.edit(book) }
            ShareLink("Share…", item: URL(fileURLWithPath: book.path))
        } else {
            Button("Download", systemImage: "icloud.and.arrow.down") { model.send("download", ["path": book.path]) }
        }
        Button("Delete", systemImage: "trash", role: .destructive) { actions.delete(book) }
    }
}

private struct DeleteButtons: View {
    let book: LibraryBook
    @Environment(LibraryModel.self) private var model

    var body: some View {
        switch book.cloud {
        case "cloud":
            Button("Remove Download") { model.send("delete", ["path": book.path]) }
            Button("Delete from iCloud Too", role: .destructive) { deleteEverywhere() }
        case nil:
            Button("Delete Book", role: .destructive) { model.send("delete", ["path": book.path]) }
        default:
            Button(book.isHere ? "Delete Book" : "Delete from iCloud", role: .destructive) { deleteEverywhere() }
        }
    }

    private func deleteEverywhere() {
        model.send("delete", ["path": book.path, "everywhere": true])
    }
}

private func deleteMessage(_ book: LibraryBook) -> String {
    switch book.cloud {
    case "cloud": "Removing the download keeps the book, your place and your highlights in iCloud."
    case nil: "The file, your progress and your highlights are removed from this device."
    default: "The book is removed from iCloud. Devices that have downloaded it keep their copy."
    }
}

private struct StatusButtons: View {
    let book: LibraryBook
    @Environment(LibraryModel.self) private var model

    var body: some View {
        if book.status != .complete {
            Button("Mark as Finished", systemImage: "checkmark.circle") { set("complete") }
        }
        if book.status == .complete || book.status == .abandoned {
            Button("Mark as Reading", systemImage: "book") { set("reading") }
        }
        if book.status == .reading {
            Button("Put on Hold", systemImage: "pause.circle") { set("abandoned") }
        }
    }

    private func set(_ status: String) {
        model.send("set_status", ["path": book.path, "status": status])
    }
}

private struct CollectionMenu: View {
    let book: LibraryBook
    let newCollection: () -> Void
    @Environment(LibraryModel.self) private var model

    var body: some View {
        Menu("Collections", systemImage: "bookmark") {
            ForEach(model.collections.filter { !$0.isAutomatic }) { collection in
                let isIn = collection.files?.contains(book.path) ?? false
                Toggle(collection.title, isOn: .init(get: { isIn }, set: { on in
                    model.send("collect", ["path": book.path, "collection": collection.name, "on": on])
                }))
            }
            Button("New Collection…", systemImage: "plus", action: newCollection)
        }
    }
}

/// The library's own menu, on every top-level screen.
private struct LibraryToolbar: ToolbarContent {
    let model: LibraryModel
    let actions: LibraryActions

    var body: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu("More", systemImage: "ellipsis") {
                Button("Add Books…", systemImage: "plus") { actions.add() }
                Button("Add Folder from Files…", systemImage: "folder.badge.plus") { model.send("add_cloud_folder") }
                Button("New Collection…", systemImage: "bookmark") { actions.newCollection(nil) }
                if CatalogModel.shared.isEnabled {
                    Button("Add Catalog…", systemImage: "globe") { actions.catalogs.form = .new }
                }
                Button("Look for New Books", systemImage: "arrow.clockwise") { model.send("reload") }
                Divider()
                Button("Reading Stats", systemImage: "chart.bar") { model.send("stats") }
                Button("iCloud", systemImage: "icloud") { model.send("icloud") }
                Button("Hardcover", systemImage: "books.vertical") { actions.showsHardcover = true }
                Button("Backup", systemImage: "externaldrive") { model.send("backup") }
                Button("File Browser", systemImage: "folder") { model.send("file_browser") }
                Button("Settings and Tools", systemImage: "gearshape") { model.send("menu") }
            }
        }
    }
}

// MARK: - Home

private struct HomeView: View {
    @Environment(LibraryModel.self) private var model
    @Environment(LibraryActions.self) private var actions

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 32) {
                if !model.reading.isEmpty {
                    ContinueRow(books: Array(model.reading.prefix(12)))
                }
                if let today = model.today, !model.books.isEmpty {
                    VStack(spacing: 20) {
                        GoalRow(today: today)
                        if model.hasNotes { ReviewRow() }
                    }
                }
                if !model.upNext.isEmpty {
                    CoverRow(title: "Next in Series", books: model.upNext)
                }
                CoverRow(title: "Recently Added", books: model.recentlyAdded)
                ForEach((model.shelves[.collection] ?? []).filter { !$0.books.isEmpty }) { shelf in
                    CoverRow(title: shelf.title, books: shelf.books, ref: shelf.ref)
                }
                ForEach((model.shelves[.series] ?? []).filter { $0.books.count > 1 }) { shelf in
                    CoverRow(title: shelf.title, books: shelf.books, ref: shelf.ref)
                }
            }
            .padding(.vertical, 12)
        }
        .overlay { LibraryPlaceholder() }
        .refreshable { model.send("reload") }
        .navigationTitle("Home")
        .toolbar { LibraryToolbar(model: model, actions: actions) }
        .safeAreaInset(edge: .bottom) { ReadingStatus() }
    }
}

private struct GoalRow: View {
    let today: ReadingToday
    @Environment(LibraryModel.self) private var model

    var body: some View {
        Button { model.send("stats") } label: {
            HStack(spacing: 14) {
                GoalRing(seconds: today.seconds, goal: today.goal).frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(today.seconds >= Double(today.goal * 60) ? "Reading goal reached"
                        : "\(readingTime(today.seconds)) of \(today.goal) min today")
                        .font(.headline).monospacedDigit()
                    if today.streak > 0 {
                        Text("\(dayCount(today.streak)) in a row").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows your reading statistics")
    }
}

private struct ReviewRow: View {
    @Environment(LibraryModel.self) private var model

    var body: some View {
        Button { model.send("review") } label: {
            HStack(spacing: 14) {
                Image(systemName: model.reviewed ? "checkmark.circle.fill" : "highlighter")
                    .font(.title2).foregroundStyle(.tint).frame(width: 36, height: 36)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Daily Highlights").font(.headline)
                    Text(model.reviewed ? "Done for today" : "A few from all your books")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .accessibilityElement(children: .combine)
    }
}

/// While books are being read for the first time.
private struct ReadingStatus: View {
    @Environment(LibraryModel.self) private var model

    var body: some View {
        if model.left > 0 {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(model.left == 1 ? "Reading 1 book’s details" : "Reading \(model.left) books’ details")
                    .font(.footnote).monospacedDigit()
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.regularMaterial, in: .capsule)
            .padding(.bottom, 8)
        }
    }
}

private struct LibraryPlaceholder: View {
    @Environment(LibraryModel.self) private var model
    @Environment(LibraryActions.self) private var actions

    var body: some View {
        if model.books.isEmpty {
            if model.loading {
                ProgressView()
            } else {
                ContentUnavailableView {
                    Label("No Books Yet", systemImage: "books.vertical")
                } description: {
                    Text("Add EPUBs, PDFs, comics and other books from Files, or share them to KOReader from another app.")
                } actions: {
                    Button("Add Books", action: actions.add).buttonStyle(.borderedProminent)
                }
            }
        }
    }
}

private struct RowHeader: View {
    let title: String
    var ref: Shelf.Ref?

    var body: some View {
        Group {
            if let ref {
                NavigationLink(value: ref) {
                    HStack(spacing: 4) {
                        Text(title)
                        Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            } else {
                Text(title)
            }
        }
        .font(.title2.bold())
        .accessibilityAddTraits(.isHeader)
        .padding(.horizontal, 20)
    }
}

private struct ContinueRow: View {
    let books: [LibraryBook]
    @Environment(LibraryModel.self) private var model
    @ScaledMetric(relativeTo: .body) private var cardWidth = 300.0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RowHeader(title: "Continue Reading")
            ScrollView(.horizontal) {
                LazyHStack(spacing: 12) {
                    ForEach(books) { book in
                        Button { model.open(book) } label: { card(book) }
                            .buttonStyle(.plain)
                            .contextMenu { BookMenu(book: book) }
                            .accessibilityLabel(bookLabel(book))
                            .accessibilityHint("Opens the book")
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .contentMargins(.horizontal, 20, for: .scrollContent)
            .scrollIndicators(.hidden)
        }
    }

    private func card(_ book: LibraryBook) -> some View {
        HStack(alignment: .center, spacing: 16) {
            CoverView(book: book, width: 84)
            VStack(alignment: .leading, spacing: 4) {
                Text(book.title).font(.headline).lineLimit(3)
                if let author = book.author {
                    Text(author).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                ProgressView(value: book.progress)
                Text(book.progressLabel)
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .frame(width: min(cardWidth, 380))
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 16))
        .contentShape(.contextMenuPreview, .rect(cornerRadius: 16))
    }
}

private struct CoverRow: View {
    let title: String
    let books: [LibraryBook]
    var ref: Shelf.Ref?

    var body: some View {
        if !books.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                RowHeader(title: title, ref: ref)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(books) { BookCell(book: $0, width: 112) }
                    }
                }
                .contentMargins(.horizontal, 20, for: .scrollContent)
                .scrollIndicators(.hidden)
            }
        }
    }
}

// MARK: - Cells

private func bookLabel(_ book: LibraryBook) -> String {
    var parts = [book.title]
    if let author = book.author { parts.append(author) }
    switch book.status {
    case .new: break
    case .reading: parts.append("\(book.progress.formatted(.percent.precision(.fractionLength(0)))) read")
    case .complete: parts.append("Finished")
    case .abandoned: parts.append("On hold")
    }
    if !book.isHere { parts.append("In iCloud, not downloaded") }
    return parts.joined(separator: ", ")
}

/// A cover with a line on where the reader is in it.
private struct BookCell: View {
    let book: LibraryBook
    let width: CGFloat
    @Environment(LibraryActions.self) private var actions

    var body: some View {
        Button { actions.show(book) } label: {
            VStack(alignment: .leading, spacing: 6) {
                CoverView(book: book, width: width)
                StatusLine(book: book)
            }
            .frame(width: width)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu { BookMenu(book: book) }
        .accessibilityLabel(bookLabel(book))
    }
}

private struct StatusLine: View {
    let book: LibraryBook

    var body: some View {
        HStack(spacing: 5) {
            switch book.cloud {
            case "only": Image(systemName: "icloud.and.arrow.down")
            case "down": ProgressView().controlSize(.mini)
            case "up": Image(systemName: "icloud.and.arrow.up")
            default: EmptyView()
            }
            switch book.status {
            case .new: Text(book.format)
            case .reading: Text(book.progressLabel).monospacedDigit()
            case .complete: Label("Finished", systemImage: "checkmark.circle.fill")
            case .abandoned: Label("On hold", systemImage: "pause.circle")
            }
        }
        .labelStyle(CompactLabel())
        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }
}

private struct CompactLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.icon; configuration.title }
    }
}

private struct BookRow: View {
    let book: LibraryBook
    @Environment(LibraryActions.self) private var actions

    var body: some View {
        Button { actions.show(book) } label: {
            HStack(spacing: 14) {
                CoverView(book: book, width: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(book.title).font(.body.weight(.medium)).lineLimit(2)
                    if let author = book.author {
                        Text(author).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if let series = book.seriesLabel {
                        Text(series).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                StatusLine(book: book)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu { BookMenu(book: book) }
        .accessibilityLabel(bookLabel(book))
    }
}

// MARK: - All books, or a shelf's

private enum BookSource: Hashable {
    case all
    case shelf(Shelf.Ref)
}

private enum ViewStyle: String, CaseIterable, Identifiable {
    case grid, list, series
    var id: String { rawValue }
    var title: String { self == .grid ? "Grid" : self == .list ? "List" : "Series" }
    var symbol: String { self == .grid ? "square.grid.2x2" : self == .list ? "list.bullet" : "square.stack" }
}

private enum SortOrder: String, CaseIterable, Identifiable {
    case shelf, recent, title, author, series, added
    var id: String { rawValue }
    var title: String {
        switch self {
        case .shelf: "Shelf Order"
        case .recent: "Recently Read"
        case .title: "Title"
        case .author: "Author"
        case .series: "Series"
        case .added: "Recently Added"
        }
    }
}

private enum StatusFilter: String, CaseIterable, Identifiable {
    case all, new, reading, complete, abandoned
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: "All Books"
        case .new: "Unread"
        case .reading: "Reading"
        case .complete: "Finished"
        case .abandoned: "On Hold"
        }
    }
}

private struct BooksView: View {
    let title: String
    let source: BookSource
    @Environment(LibraryModel.self) private var model
    @Environment(LibraryActions.self) private var actions
    @AppStorage("library_view") private var style = ViewStyle.grid
    @AppStorage("library_sort") private var allSort = SortOrder.recent
    @State private var shelfSort = SortOrder.shelf
    @State private var filter = StatusFilter.all
    @State private var removing = false

    private var sort: Binding<SortOrder> { source == .all ? $allSort : $shelfSort }

    var body: some View {
        let books = visibleBooks
        content(books)
            .overlay {
                if model.books.isEmpty {
                    LibraryPlaceholder()
                } else if books.isEmpty {
                    if filter != .all {
                        ContentUnavailableView {
                            Label("No \(filter.title) Books", systemImage: "line.3.horizontal.decrease")
                        } actions: {
                            Button("Show All Books") { filter = .all }
                        }
                    } else {
                        ContentUnavailableView("No Books Here", systemImage: "bookmark",
                            description: Text("Touch and hold a book and choose Collections to add it."))
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(source == .all ? .large : .inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) { viewMenu }
                if source == .all { LibraryToolbar(model: model, actions: actions) }
            }
            .confirmationDialog("Delete the collection “\(title)”?", isPresented: $removing, titleVisibility: .visible) {
                Button("Delete Collection", role: .destructive) {
                    if case .shelf(let ref) = source { model.send("remove_collection", ["name": ref.name]) }
                }
            } message: {
                Text("Its books stay in your library.")
            }
    }

    private var visibleBooks: [LibraryBook] {
        var books: [LibraryBook]
        switch source {
        case .all: books = model.books // by title
        case .shelf(let ref): books = model.shelf(ref)?.books ?? []
        }
        if filter != .all { books = books.filter { $0.status.rawValue == filter.rawValue } }
        switch sort.wrappedValue {
        case .shelf: break
        case .title: if source != .all { books = books.sortedByTitle() }
        case .recent: books.sort { ($0.opened ?? 0, $0.added) > ($1.opened ?? 0, $1.added) }
        case .added: books.sort { $0.added > $1.added }
        case .author:
            books = books.sorted(on: { $0.author ?? "\u{10FFFF}" }) { $0.localizedStandardCompare($1) == .orderedAscending }
        case .series:
            books.sort {
                let order = ($0.series ?? "\u{10FFFF}").localizedStandardCompare($1.series ?? "\u{10FFFF}")
                return order == .orderedSame ? ($0.series_index ?? 0) < ($1.series_index ?? 0) : order == .orderedAscending
            }
        }
        return books
    }

    @ViewBuilder private func content(_ books: [LibraryBook]) -> some View {
        switch style {
        case .list:
            List(books) { BookRow(book: $0) }.listStyle(.plain)
        case .grid:
            ScrollView {
                CoverGrid { width in
                    ForEach(books) { BookCell(book: $0, width: width) }
                }
            }
        case .series:
            ScrollView {
                CoverGrid { width in
                    ForEach(stacks(books)) { stack in
                        if stack.books.count > 1 {
                            NavigationLink(value: stack.ref) { StackCell(shelf: stack, width: width) }
                                .buttonStyle(.plain)
                        } else if let book = stack.books.first {
                            BookCell(book: book, width: width)
                        }
                    }
                }
            }
        }
    }

    /// Each series once, where its first book would be; other books on their own.
    private func stacks(_ books: [LibraryBook]) -> [Shelf] {
        var order: [Shelf.Ref] = []
        var groups: [Shelf.Ref: [LibraryBook]] = [:]
        for book in books {
            let ref = Shelf.Ref(kind: book.series == nil ? .folder : .series, name: book.series ?? book.path)
            if groups[ref] == nil { order.append(ref) }
            groups[ref, default: []].append(book)
        }
        return order.map { ref in
            let books = groups[ref] ?? []
            return Shelf(ref: ref, title: ref.name,
                         books: books.sorted { ($0.series_index ?? 0) < ($1.series_index ?? 0) })
        }
    }

    private var viewMenu: some View {
        Menu {
            Picker("View", selection: $style) {
                ForEach(ViewStyle.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
            Picker("Sort By", selection: sort) {
                ForEach(SortOrder.allCases.filter { source != .all || $0 != .shelf }) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            Picker("Show", selection: $filter) {
                ForEach(StatusFilter.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            if case .shelf(let ref) = source, ref.kind == .collection,
               model.collections.first(where: { $0.name == ref.name })?.fixed != true {
                Divider()
                Button("Delete Collection", systemImage: "trash", role: .destructive) { removing = true }
            }
        } label: {
            Label("View Options", systemImage: filter == .all
                ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityValue(filter == .all ? "" : filter.title)
    }
}

/// Columns that fill the width, at least 100 points each.
private struct CoverGrid<Content: View>: View {
    @ViewBuilder let content: (CGFloat) -> Content
    @State private var available: CGFloat = 0

    private let spacing: CGFloat = 20
    private var columns: Int { max(2, Int((available + spacing) / (available > 600 ? 150 : 120))) }
    private var width: CGFloat { max(60, ((available - spacing * CGFloat(columns - 1)) / CGFloat(columns)).rounded(.down)) }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: spacing, alignment: .top), count: columns),
                  alignment: .leading, spacing: 24) {
            if available > 0 { content(width) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { available = $0 }
        .padding(20)
    }
}

private struct StackCell: View {
    let shelf: Shelf
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                ForEach(Array(shelf.books.prefix(3).enumerated()).reversed(), id: \.element.id) { index, book in
                    CoverView(book: book, width: width * 0.86)
                        .offset(x: width * 0.07 * CGFloat(index), y: -width * 0.05 * CGFloat(index))
                }
            }
            .frame(width: width, height: width * 1.5, alignment: .bottomLeading)
            Text(shelf.title).font(.caption.weight(.medium)).lineLimit(2)
            Text("^[\(shelf.books.count) book](inflect: true)").font(.caption).foregroundStyle(.secondary)
        }
        .frame(width: width, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(shelf.title), ^[\(shelf.books.count) book](inflect: true)"))
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Shelves

private struct ShelfKindsView: View {
    @Environment(LibraryModel.self) private var model
    @Environment(LibraryActions.self) private var actions

    var body: some View {
        List {
            Section {
                ForEach(Shelf.Kind.allCases) { kind in
                    NavigationLink(value: kind) {
                        Label(kind.title, systemImage: kind.symbol)
                            .badge(model.shelves[kind]?.count ?? 0)
                    }
                }
            }
            CatalogsSection(actions: actions.catalogs) { server in
                NavigationLink(value: CatalogRef(server)) { Label(server.title, systemImage: "globe") }
            }
        }
        .navigationTitle("Shelves")
        .toolbar { LibraryToolbar(model: model, actions: actions) }
    }
}

private struct ShelvesView: View {
    let kind: Shelf.Kind
    @Environment(LibraryModel.self) private var model
    @Environment(LibraryActions.self) private var actions

    var body: some View {
        let shelves = model.shelves[kind] ?? []
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 32) {
                ForEach(shelves) { shelf in
                    if shelf.books.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            RowHeader(title: shelf.title, ref: shelf.ref)
                            Text("No books yet").foregroundStyle(.secondary).padding(.horizontal, 20)
                        }
                    } else {
                        CoverRow(title: shelf.title, books: shelf.books, ref: shelf.ref)
                    }
                }
            }
            .padding(.vertical, 12)
        }
        .overlay {
            if shelves.isEmpty {
                ContentUnavailableView("No \(kind.title)", systemImage: kind.symbol, description: Text(emptyText))
            }
        }
        .navigationTitle(kind.title)
        .toolbar {
            if kind == .collection {
                ToolbarItem(placement: .primaryAction) {
                    Button("New Collection", systemImage: "plus") { actions.newCollection(nil) }
                }
            }
        }
    }

    private var emptyText: String {
        switch kind {
        case .folder: "Books in folders inside your library show here, by folder."
        case .collection: "Make a collection to group books your own way."
        default: "This comes from the books themselves, and none of yours say."
        }
    }
}

// MARK: - Search

private struct SearchView: View {
    @Environment(LibraryModel.self) private var model
    @State private var text = ""

    var body: some View {
        let found = model.search(text)
        List(found) { BookRow(book: $0) }
            .listStyle(.plain)
            .overlay {
                if text.isEmpty {
                    ContentUnavailableView("Search Your Library", systemImage: "magnifyingglass",
                        description: Text("Find books by title, author, series or genre."))
                } else if found.isEmpty {
                    ContentUnavailableView.search(text: text)
                }
            }
            .navigationTitle("Search")
            .searchable(text: $text, prompt: "Title, author, series or genre")
            .autocorrectionDisabled()
    }
}

// MARK: - Book card

private struct BookCard: View {
    let path: String
    @Environment(LibraryModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var expanded = false
    @State private var deleting = false
    @State private var resetting = false
    @State private var naming = false
    @State private var editing = false
    @State private var newName = ""

    private var detail: LibraryDetail? { model.detail?.path == path ? model.detail : nil }

    var body: some View {
        NavigationStack {
            ScrollView {
                if let book = model.byPath[path] {
                    VStack(alignment: .leading, spacing: 24) {
                        header(book)
                        buttons(book)
                        if let text = detail?.description { blurb(text) }
                        if let id = detail?.id {
                            HardcoverRow(id: id, title: book.title, author: book.authors?.first, isbn: detail?.isbn,
                                         progress: .init(status: book.status.rawValue, percent: book.progress, rating: book.rating ?? 0))
                        }
                        facts(book)
                    }
                    .padding(20)
                    .frame(maxWidth: 640)
                    .frame(maxWidth: .infinity)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    if let book = model.byPath[path] { menu(book) }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        // Covers behind glass would show through the text.
        .presentationBackground(Color(.systemBackground))
        .onAppear { model.send("describe", ["path": path]) }
        .onChange(of: model.byPath[path] == nil) { _, gone in if gone { dismiss() } }
        .sheet(isPresented: $editing) {
            if let book = model.byPath[path] { EditDetailsView(book: book).environment(model) }
        }
        .confirmationDialog("Delete this book?", isPresented: $deleting, titleVisibility: .visible) {
            if let book = model.byPath[path] { DeleteButtons(book: book).environment(model) }
        } message: {
            if let book = model.byPath[path] { Text(deleteMessage(book)) }
        }
        .confirmationDialog("Reset this book?", isPresented: $resetting, titleVisibility: .visible) {
            Button("Reset", role: .destructive) { model.send("reset", ["path": path]) }
        } message: {
            Text(detail?.synced == true
                ? "It starts from the beginning. Its highlights, notes, rating and appearance are erased, here and on your other devices. This can’t be undone."
                : "It starts from the beginning. Its highlights, notes, rating and appearance are erased. This can’t be undone.")
        }
        .alert("New Collection", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Create") { model.send("collect", ["path": path, "collection": newName, "on": true]) }
        }
    }

    private func header(_ book: LibraryBook) -> some View {
        HStack(alignment: .top, spacing: 20) {
            CoverView(book: book, width: 112)
            VStack(alignment: .leading, spacing: 6) {
                Text(book.title).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                if let author = book.author { Text(author).foregroundStyle(.secondary) }
                if let series = book.seriesLabel { Text(series).font(.subheadline).foregroundStyle(.secondary) }
                RatingView(rating: book.rating ?? 0) { rating in
                    model.send("set_rating", ["path": path, "rating": rating])
                }
                .padding(.top, 6)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func buttons(_ book: LibraryBook) -> some View {
        VStack(spacing: 14) {
            if book.status == .reading || book.status == .abandoned {
                HStack(spacing: 12) {
                    ProgressView(value: book.progress)
                    Text(book.progress, format: .percent.precision(.fractionLength(0)))
                        .font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if let device = book.device {
                Label("Last read on \(device)", systemImage: "icloud").font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button {
                dismiss()
                model.open(book)
            } label: {
                HStack(spacing: 8) {
                    if book.cloud == "down" { ProgressView() }
                    Text(book.cloud == "down" ? "Downloading" : !book.isHere ? "Download and Read"
                        : book.status == .new ? "Read" : book.status == .complete ? "Read Again" : "Continue Reading")
                }
                .font(.headline).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(book.cloud == "down")
        }
    }

    private func blurb(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text).lineLimit(expanded ? nil : 6).textSelection(.enabled)
            if text.count > 280 {
                Button(expanded ? "Show Less" : "Show More") { withAnimation { expanded.toggle() } }
                    .font(.subheadline.weight(.medium))
            }
        }
    }

    private func facts(_ book: LibraryBook) -> some View {
        VStack(spacing: 0) {
            if let opened = book.opened {
                fact("Last read", Date(timeIntervalSince1970: opened).formatted(.relative(presentation: .named)))
            }
            if let pages = book.pages { fact("Pages", pages.formatted()) }
            if let highlights = detail?.highlights, highlights > 0 { fact("Highlights", highlights.formatted()) }
            if let notes = detail?.notes, notes > 0 { fact("Notes", notes.formatted()) }
            if let genres = book.genres { fact("Genres", genres.joined(separator: ", ")) }
            if let language = detail?.language {
                fact("Language", Locale.current.localizedString(forIdentifier: language) ?? language)
            }
            fact("Added", Date(timeIntervalSince1970: book.added).formatted(date: .abbreviated, time: .omitted))
            if let size = detail?.size {
                fact("File", "\(book.format), \(Int64(size).formatted(.byteCount(style: .file)))")
            }
        }
    }

    private func fact(_ name: String, _ value: String) -> some View {
        VStack(spacing: 0) {
            LabeledContent(name, value: value).font(.subheadline).padding(.vertical, 10)
            Divider()
        }
    }

    /// For what KOReader asks about in a dialog of its own.
    private func leave(_ event: String) {
        dismiss()
        model.send(event, ["path": path])
    }

    private func menu(_ book: LibraryBook) -> some View {
        Menu("More", systemImage: "ellipsis") {
            if book.isHere {
                StatusButtons(book: book)
                CollectionMenu(book: book) { newName = ""; naming = true }
                if book.status != .new {
                    Button("Mark as Unread", systemImage: "circle") {
                        model.send("set_status", ["path": path, "status": "new"])
                    }
                }
                Divider()
                Button("Edit Details…", systemImage: "pencil") { editing = true }
                ShareLink("Share…", item: URL(fileURLWithPath: path))
                Menu("File", systemImage: "doc") {
                    Button("Rename…", systemImage: "character.cursor.ibeam") { leave("rename") }
                    Button("Open With…", systemImage: "arrow.up.forward.app") { leave("open_with") }
                    if detail?.can_reset == true {
                        Button("Reset…", systemImage: "arrow.counterclockwise") { resetting = true }
                    }
                }
            } else {
                Button("Download", systemImage: "icloud.and.arrow.down") { model.send("download", ["path": path]) }
            }
            Button("Delete", systemImage: "trash", role: .destructive) { deleting = true }
        }
    }
}

struct RatingView: View {
    let rating: Int
    let set: (Int) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(1...5, id: \.self) { star in
                Button { set(star == rating ? 0 : star) } label: {
                    Image(systemName: star <= rating ? "star.fill" : "star")
                        .foregroundStyle(star <= rating ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                        .frame(width: 28, height: 32).contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Rating")
        .accessibilityValue(rating == 0 ? "None" : "\(rating) of 5 stars")
        .accessibilityAdjustableAction { direction in
            set(direction == .increment ? min(rating + 1, 5) : max(rating - 1, 0))
        }
    }
}
