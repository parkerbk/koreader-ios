//
// CatalogViews.swift
//
// OPDS catalogs in the library: free books, or your own from calibre or another
// server. Lua reads them with KOReader's OPDS plugin and downloads the books
// (frontend/apps/filemanager/catalogs.lua); the pictures are loaded here.
//

import ImageIO
import SwiftUI
import UIKit

struct CatalogServer: Decodable, Identifiable, Hashable {
    /// Its place in the plugin's list.
    var id: Int
    var title: String
    var url: String
    var username: String?
    var has_password: Bool?
    /// For the pictures: the Authorization header.
    var login: String?
}

/// A list in a catalog: its first page, a part of it, or what a search found.
struct CatalogRef: Hashable {
    var server: CatalogServer
    var title: String
    var url: String
    var search: String?
    var key: String { [server.url, url, search ?? ""].joined(separator: "\n") }
}

extension CatalogRef {
    /// A catalog's first page.
    init(_ server: CatalogServer) { self.init(server: server, title: server.title, url: server.url) }
}

struct CatalogEntry: Decodable, Identifiable, Hashable {
    struct Format: Decodable, Identifiable, Hashable {
        var id: Int
        var name: String
        var note: String?
        var size: Double?

        var label: String { [name, note].compactMap { $0 }.joined(separator: ", ") }
    }

    var id: Int
    var title: String
    var author: String?
    var summary: String?
    var image: String?
    var thumbnail: String?
    /// Another list, when it isn't a book.
    var url: String?
    var formats: [Format]?
    /// Set once it's here: the catalog it came from.
    var server: CatalogServer?
}

private struct CatalogUpdate: Decodable {
    struct Page: Decodable {
        var key: String
        var entries: [CatalogEntry]?
        var next: String?
        var search: String?
        var error: String?
    }
    struct Download: Decodable {
        var id: Int
        var path: String?
        var error: String?
    }

    var enabled: Bool?
    var servers: [CatalogServer]?
    var page: Page?
    var download: Download?
}

@MainActor
@Observable
final class CatalogModel {
    static let shared = CatalogModel()

    @MainActor
    @Observable
    final class Page {
        fileprivate(set) var entries: [CatalogEntry] = []
        fileprivate(set) var next: String?
        fileprivate(set) var search: String?
        fileprivate(set) var error: String?
        fileprivate(set) var isLoading = false
        fileprivate(set) var isLoaded = false
    }

    enum Download: Equatable {
        case busy, done(String), failed(String)
    }

    /// Lua sends them whenever the library comes up.
    private(set) var servers: [CatalogServer] = []
    /// The OPDS plugin is on.
    private(set) var isEnabled = false
    private(set) var downloads: [Int: Download] = [:]
    @ObservationIgnored private var pages: [String: Page] = [:]

    func page(_ ref: CatalogRef) -> Page {
        if let page = pages[ref.key] { return page }
        let page = Page()
        pages[ref.key] = page
        return page
    }

    func load(_ ref: CatalogRef) {
        let page = page(ref)
        guard !page.isLoading, !page.isLoaded else { return }
        fetch(ref, page, url: ref.url, search: ref.search)
    }

    func loadMore(_ ref: CatalogRef) {
        let page = page(ref)
        guard !page.isLoading, page.error == nil, let next = page.next else { return }
        fetch(ref, page, url: next, search: nil)
    }

    /// From its first page again, or the one that failed.
    func reload(_ ref: CatalogRef) {
        let page = page(ref)
        guard !page.isLoading else { return }
        if page.error != nil, page.isLoaded, let next = page.next {
            fetch(ref, page, url: next, search: nil)
        } else {
            page.isLoaded = false
            fetch(ref, page, url: ref.url, search: ref.search)
        }
    }

    private func fetch(_ ref: CatalogRef, _ page: Page, url: String, search: String?) {
        page.isLoading = true
        page.error = nil
        var values: [String: Any] = ["server": ref.server.id, "url": url, "key": ref.key]
        values["search"] = search
        send("fetch", values)
    }

    func download(_ entry: CatalogEntry, _ format: CatalogEntry.Format) {
        guard downloads[entry.id] != .busy else { return }
        downloads[entry.id] = .busy
        send("download", ["id": entry.id, "format": format.id])
    }

    func save(_ values: [String: Any]) { send("save", values) }

    func delete(_ server: CatalogServer) { send("delete", ["id": server.id, "url": server.url]) }

    private func send(_ event: String, _ values: [String: Any] = [:]) {
        postScreenEvent("catalogs", event, values)
    }

    fileprivate func apply(_ update: CatalogUpdate) {
        if let enabled = update.enabled {
            isEnabled = enabled
            let next = update.servers ?? []
            if servers != next {
                servers = next
                // Places in the list, addresses or logins may have changed.
                pages = [:]
            }
        }
        if let answer = update.page, let page = pages[answer.key] {
            page.isLoading = false
            page.error = answer.error
            if answer.error == nil {
                let server = servers.first { answer.key.hasPrefix($0.url + "\n") }
                let entries = (answer.entries ?? []).map { entry in
                    var entry = entry
                    entry.server = server
                    return entry
                }
                if page.isLoaded { page.entries += entries } else { page.entries = entries }
                page.isLoaded = true
                page.next = answer.next
                page.search = answer.search ?? page.search
            }
        }
        if let download = update.download {
            downloads[download.id] = if let path = download.path { .done(path) } else {
                .failed(download.error ?? "The book couldn’t be downloaded.")
            }
        }
    }
}

/// What Lua has to say about catalogs, as JSON.
@_cdecl("ko_ios_catalogs_update")
public func ko_ios_catalogs_update(_ json: UnsafePointer<CChar>) {
    let data = Data(bytes: json, count: strlen(json))
    DispatchQueue.main.async {
        do {
            CatalogModel.shared.apply(try JSONDecoder().decode(CatalogUpdate.self, from: data))
        } catch {
            NSLog("ko_ios_catalogs_update: %@", String(describing: error))
        }
    }
}

// MARK: - Pictures

private final class CatalogPictures: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = CatalogPictures()

    private let cache = NSCache<NSString, UIImage>()
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpMaximumConnectionsPerHost = 4
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 60
        return URLSession(configuration: configuration)
    }()

    private static let largest = 8 * 1024 * 1024

    override init() { cache.totalCostLimit = 48 * 1024 * 1024 }

    func cached(_ address: String, pixels: Int) -> UIImage? { cache.object(forKey: "\(address)@\(pixels)" as NSString) }

    func load(_ address: String, from server: CatalogServer?, pixels: Int) async -> UIImage? {
        if let image = cached(address, pixels: pixels) { return image }
        guard let url = URL(string: address), ["http", "https", "data"].contains(url.scheme?.lowercased()) else { return nil }
        var request = URLRequest(url: url)
        if let login = server?.login, let home = URL(string: server?.url ?? ""), Self.isSameServer(home, url) {
            request.setValue(login, forHTTPHeaderField: "Authorization")
        }
        guard let data = try? await receive(request),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels,
              ] as CFDictionary) else { return nil }
        let image = UIImage(cgImage: small)
        cache.setObject(image, forKey: "\(address)@\(pixels)" as NSString, cost: small.bytesPerRow * small.height)
        return image
    }

    /// Stops as soon as it's too much for a cover, whatever the server says.
    private func receive(_ request: URLRequest) async throws -> Data? {
        let (bytes, response) = try await session.bytes(for: request, delegate: self)
        guard (response as? HTTPURLResponse).map({ $0.statusCode == 200 }) ?? true,
              response.expectedContentLength <= Int64(Self.largest) else {
            bytes.task.cancel()
            return nil
        }
        var data = Data()
        data.reserveCapacity(max(0, Int(response.expectedContentLength)))
        for try await byte in bytes {
            data.append(byte)
            if data.count > Self.largest {
                bytes.task.cancel()
                return nil
            }
        }
        return data
    }

    /// The login goes to the catalog's own server only.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let from = task.originalRequest, let login = from.value(forHTTPHeaderField: "Authorization") else { return request }
        var request = request
        let isSame = if let a = from.url, let b = request.url { Self.isSameServer(a, b) } else { false }
        request.setValue(isSame ? login : nil, forHTTPHeaderField: "Authorization")
        return request
    }

    private static func isSameServer(_ a: URL, _ b: URL) -> Bool {
        a.scheme?.lowercased() == b.scheme?.lowercased() && a.host()?.lowercased() == b.host()?.lowercased() && a.port == b.port
    }
}

struct CatalogCover: View {
    let entry: CatalogEntry
    let width: CGFloat
    var isLarge = false
    @Environment(\.displayScale) private var scale
    @State private var image: UIImage?

    private var address: String? { isLarge ? entry.image : entry.thumbnail }
    private var pixels: Int { Int(width * 1.5 * scale) }

    var body: some View {
        Group {
            if let image = image ?? address.flatMap({ CatalogPictures.shared.cached($0, pixels: pixels) }) {
                Image(uiImage: image).resizable().scaledToFit()
                    .clipShape(.rect(cornerRadius: 4))
                    .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5) }
                    .frame(width: width, height: (width * 1.5).rounded(), alignment: isLarge ? .center : .bottom)
                    .accessibilityHidden(true)
            } else {
                CoverImage(path: nil, title: entry.title, author: entry.author, width: width)
            }
        }
        .task(id: address) {
            guard let address else { return }
            image = await CatalogPictures.shared.load(address, from: entry.server, pixels: pixels)
        }
    }
}

// MARK: - The list of catalogs

@MainActor
@Observable
final class CatalogActions {
    enum Form: Identifiable {
        case new, edit(CatalogServer)
        var id: Int {
            switch self {
            case .new: 0
            case .edit(let server): server.id
            }
        }
        var server: CatalogServer? {
            if case .edit(let server) = self { server } else { nil }
        }
    }

    var form: Form?
    var toDelete: CatalogServer?
}

/// On the Shelves tab and in the sidebar, each with its own kind of row.
struct CatalogsSection<Row: View>: View {
    private let model = CatalogModel.shared
    private let actions: CatalogActions
    private let row: (CatalogServer) -> Row

    init(actions: CatalogActions, @ViewBuilder row: @escaping (CatalogServer) -> Row) {
        self.actions = actions
        self.row = row
    }

    var body: some View {
        Section {
            if model.isEnabled {
                ForEach(model.servers) { server in
                    row(server)
                    .swipeActions {
                        Button("Delete", systemImage: "trash", role: .destructive) { actions.toDelete = server }
                        Button("Edit", systemImage: "pencil") { actions.form = .edit(server) }
                    }
                    .contextMenu {
                        Button("Edit", systemImage: "pencil") { actions.form = .edit(server) }
                        Button("Delete", systemImage: "trash", role: .destructive) { actions.toDelete = server }
                    }
                }
                Button("Add Catalog", systemImage: "plus") { actions.form = .new }
            }
        } header: {
            if model.isEnabled { Text("Catalogs") }
        } footer: {
            if model.isEnabled {
                Text("Books to download from the web, or from your own computer: in calibre, turn on the Content server and add its address with /opds at the end.")
            }
        }
    }
}

/// The form and the question the section opens. They go on the whole library: on a
/// section, they'd be on each of its rows.
struct CatalogSheets: ViewModifier {
    @Bindable var actions: CatalogActions

    func body(content: Content) -> some View {
        content
            .sheet(item: $actions.form) { CatalogForm(server: $0.server) }
            .confirmationDialog("Delete Catalog?",
                                isPresented: Binding { actions.toDelete != nil } set: { if !$0 { actions.toDelete = nil } },
                                titleVisibility: .visible, presenting: actions.toDelete) { server in
                Button("Delete “\(server.title)”", role: .destructive) { CatalogModel.shared.delete(server) }
            } message: { _ in
                Text("Books you downloaded from it stay.")
            }
    }
}

private struct CatalogForm: View {
    let server: CatalogServer?
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var url: String
    @State private var username: String
    @State private var password = ""
    @State private var changesPassword: Bool

    init(server: CatalogServer?) {
        self.server = server
        // What it starts with; from there on it's the user's.
        _title = State(initialValue: server?.title ?? "")
        _url = State(initialValue: server?.url ?? "")
        _username = State(initialValue: server?.username ?? "")
        _changesPassword = State(initialValue: server?.has_password != true)
    }

    private var address: String { url.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Address", text: $url, prompt: Text(verbatim: "http://192.168.1.10:8080/opds"))
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Name", text: $title, prompt: Text("Name (optional)"))
                }
                Section {
                    TextField("User Name", text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if changesPassword {
                        SecureField("Password", text: $password).textContentType(.password)
                    } else {
                        Button("Change Password") { changesPassword = true }
                    }
                } header: {
                    Text("If It Asks for a Login")
                } footer: {
                    if address.lowercased().hasPrefix("http://"), !username.isEmpty {
                        Text("This address isn’t encrypted, so others on the network could read the password. Use it at home only, or an https address.")
                    }
                }
            }
            .navigationTitle(server == nil ? "Add Catalog" : "Edit Catalog")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", systemImage: "checkmark", action: save).disabled(address.isEmpty)
                }
            }
        }
    }

    private func save() {
        var values: [String: Any] = ["title": title.trimmingCharacters(in: .whitespaces), "url": address,
                                     "username": username.trimmingCharacters(in: .whitespaces)]
        values["id"] = server?.id
        if changesPassword { values["password"] = password }
        CatalogModel.shared.save(values)
        dismiss()
    }
}

// MARK: - One list

struct CatalogPageView: View {
    let ref: CatalogRef
    private let model = CatalogModel.shared
    @State private var query = ""
    @State private var found: CatalogRef?

    var body: some View {
        let page = model.page(ref)
        List {
            ForEach(page.entries) { entry in
                if let url = entry.url {
                    NavigationLink(value: CatalogRef(server: ref.server, title: entry.title, url: url)) {
                        CatalogPartRow(entry: entry)
                    }
                } else {
                    NavigationLink(value: entry) { CatalogBookRow(entry: entry) }
                }
            }
            if page.next != nil, page.isLoaded {
                if let error = page.error {
                    Button(error, systemImage: "arrow.clockwise") { model.reload(ref) }
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .listRowSeparator(.hidden)
                        // Again for each page: its rows push this one down.
                        .id(page.entries.count)
                        .onAppear { model.loadMore(ref) }
                }
            }
        }
        .listStyle(.plain)
        .overlay { status(page) }
        .navigationTitle(ref.title)
        .navigationBarTitleDisplayMode(.inline)
        .modifier(CatalogSearch(template: page.search, query: $query) { template, text in
            found = CatalogRef(server: ref.server, title: "“\(text)”", url: template, search: text)
        })
        .navigationDestination(item: $found) { CatalogPageView(ref: $0) }
        .refreshable { model.reload(ref) }
        .task(id: ref) { model.load(ref) }
    }

    @ViewBuilder
    private func status(_ page: CatalogModel.Page) -> some View {
        if page.entries.isEmpty {
            if let error = page.error {
                ContentUnavailableView {
                    Label("Can’t Open This Catalog", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { model.reload(ref) }
                }
            } else if page.isLoading {
                ProgressView()
            } else if page.search != nil, ref.search == nil {
                ContentUnavailableView("Search This Catalog", systemImage: "magnifyingglass")
            } else if page.isLoaded {
                if let text = ref.search {
                    ContentUnavailableView.search(text: text)
                } else {
                    ContentUnavailableView("Nothing Here", systemImage: "books.vertical")
                }
            }
        }
    }
}

/// A search field, for catalogs that can be searched.
private struct CatalogSearch: ViewModifier {
    let template: String?
    @Binding var query: String
    let search: (String, String) -> Void

    func body(content: Content) -> some View {
        if let template {
            content
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search this catalog")
                .onSubmit(of: .search) {
                    let text = query.trimmingCharacters(in: .whitespaces)
                    if !text.isEmpty { search(template, text) }
                }
        } else {
            content
        }
    }
}

private struct CatalogPartRow: View {
    let entry: CatalogEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.title)
            if let summary = entry.summary {
                Text(summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct CatalogBookRow: View {
    let entry: CatalogEntry

    var body: some View {
        HStack(spacing: 14) {
            CatalogCover(entry: entry, width: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.title).font(.headline).lineLimit(2)
                if let author = entry.author {
                    Text(author).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                // Tells editions of one book apart.
                if let summary = entry.summary {
                    Text(summary.prefix(200).replacing("\n", with: " "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                CatalogDownloadStatus(id: entry.id)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct CatalogDownloadStatus: View {
    let id: Int

    var body: some View {
        switch CatalogModel.shared.downloads[id] {
        case .busy: Text("Downloading…").font(.caption).foregroundStyle(.secondary)
        case .done: Label("In your library", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.secondary)
        case .failed, nil: EmptyView()
        }
    }
}

// MARK: - One book

struct CatalogBookView: View {
    let entry: CatalogEntry
    private let model = CatalogModel.shared

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                CatalogCover(entry: entry, width: 170, isLarge: true)
                VStack(spacing: 4) {
                    Text(entry.title).font(.title2.weight(.semibold))
                    if let author = entry.author { Text(author).foregroundStyle(.secondary) }
                }
                .multilineTextAlignment(.center)
                buttons
                if let summary = entry.summary {
                    Text(summary)
                        .textSelection(.enabled)
                        .frame(maxWidth: 600, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(20)
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var buttons: some View {
        switch model.downloads[entry.id] {
        case .busy:
            HStack(spacing: 10) {
                ProgressView()
                Text("Downloading…").foregroundStyle(.secondary)
            }
        case .done(let path):
            Button("Read", systemImage: "book") { LibraryScreen.shared.model.open(path: path) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        case .failed(let error):
            Text(error).foregroundStyle(.red).multilineTextAlignment(.center)
            formats
        case nil:
            formats
        }
    }

    @ViewBuilder
    private var formats: some View {
        let formats = entry.formats ?? []
        if let first = formats.first {
            VStack(spacing: 12) {
                Button { model.download(entry, first) } label: {
                    Label("Download \(label(first))", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                if formats.count > 1 {
                    Menu("Other Formats") {
                        ForEach(formats.dropFirst()) { format in
                            Button(label(format)) { model.download(entry, format) }
                        }
                    }
                }
            }
        } else {
            Text("This book can’t be downloaded here, or not in a format KOReader reads.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private func label(_ format: CatalogEntry.Format) -> String {
        guard let size = format.size, size > 0 else { return format.label }
        return "\(format.label) (\(Int64(size).formatted(.byteCount(style: .file))))"
    }
}
