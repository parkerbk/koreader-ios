//
// Hardcover.swift
//
// Keeps a reader's Hardcover library (hardcover.app) in step with the books they
// link to it: status, progress and rating. Nothing is sent about other books.
//
// The key stays in this device's keychain. Hardcover's own rules for its API are
// at https://docs.hardcover.app/api/getting-started: setting a status starts or
// finishes a read by itself, and progress goes on the read that isn't finished.
// Before this app is for anyone but its makers, the key has to become a sign-in
// (their OAuth), which needs an app registered with them.
//

import Security
import SwiftUI
import UIKit

/// What this device knows of how far a book is.
struct HardcoverProgress: Codable, Equatable {
    /// KOReader's: new, reading, complete, abandoned (on hold)
    var status: String
    var percent: Double
    var rating: Int

    fileprivate var hardcoverStatus: Int? {
        switch status {
        case "reading": 2
        case "complete": 3
        case "abandoned": 4
        default: nil
        }
    }
}

struct HardcoverBook: Codable, Identifiable, Hashable {
    var id: Int
    var title: String
    var author: String?
    var image: String?
    var slug: String?
    var year: Int?
    var readers: Int?

    var url: URL? { slug.flatMap { URL(string: "https://hardcover.app/books/")?.appending(path: $0) } }
}

struct HardcoverLink: Codable {
    var book: HardcoverBook
    var edition: Int?
    var pages: Int?
    /// What Hardcover was last told, or what it needn't be.
    var sent: HardcoverProgress?
}

enum HardcoverError: LocalizedError {
    case notConnected, badKey, missingPermission, busy, offline, server(String)

    var errorDescription: String? {
        switch self {
        case .notConnected: "Connect to Hardcover first."
        case .badKey: "Hardcover doesn’t accept this key. It may have expired: make a new one."
        case .missingPermission: "This key doesn’t allow everything KOReader needs. Make a new one with the button."
        case .busy: "Hardcover is busy. KOReader tries again later."
        case .offline: "Hardcover couldn’t be reached. KOReader tries again later."
        case .server(let message): message
        }
    }
}

@MainActor
@Observable
final class Hardcover {
    static let shared = Hardcover()

    /// Opens Hardcover's form for a key with only what's needed.
    static let keyPage = URL(string: "https://hardcover.app/account/api/keys/new?scope=read:me:content+read:catalog:search+read:library+write:library")!

    private struct Store: Codable {
        var username: String?
        var userID: Int?
        var automatic = true
        /// Books' ids (KOReader's partial MD5) -> what they are there.
        var links: [String: HardcoverLink] = [:]
        /// What hasn't been sent yet.
        var pending: [String: HardcoverProgress] = [:]
    }

    private var store = Store()
    private(set) var error: String?
    private(set) var isWorking = false
    @ObservationIgnored private var hasBadKey = false
    @ObservationIgnored private var background = UIBackgroundTaskIdentifier.invalid

    var isConnected: Bool { store.userID != nil }
    var username: String? { store.username }
    var linkCount: Int { store.links.count }
    var pendingCount: Int { store.pending.count }
    var isAutomatic: Bool {
        get { store.automatic }
        set {
            store.automatic = newValue
            save()
            if newValue { send() }
        }
    }

    private static let file = URL.applicationSupportDirectory.appending(path: "hardcover.json")

    private init() {
        if let data = try? Data(contentsOf: Self.file), let saved = try? JSONDecoder().decode(Store.self, from: data) { store = saved }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Hardcover.shared.retry() }
        }
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
            try JSONEncoder().encode(store).write(to: Self.file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            NSLog("hardcover: couldn't save: %@", error.localizedDescription)
        }
    }

    // MARK: Account

    func connect(_ text: String) async throws {
        var key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.lowercased().hasPrefix("bearer ") { key = key.dropFirst(7).trimmingCharacters(in: .whitespaces) }
        guard !key.isEmpty, key.allSatisfy({ $0.isASCII && !$0.isWhitespace }) else { throw HardcoverError.badKey }
        struct Me: Decodable {
            struct User: Decodable { var id: Int; var username: String? }
            var me: [User]
        }
        let answer: Me = try await HardcoverAPI.call("query { me { id username } }", key: key)
        guard let user = answer.me.first else { throw HardcoverError.badKey }
        guard HardcoverKey.save(key) else { throw HardcoverError.server("The key couldn’t be saved in this device’s keychain.") }
        // Another account knows nothing of what the last one was told.
        if store.userID != nil, store.userID != user.id { store.links = [:]; store.pending = [:] }
        store.userID = user.id
        store.username = user.username
        hasBadKey = false
        error = nil
        save()
        send()
    }

    func disconnect() {
        HardcoverKey.delete()
        store = Store()
        error = nil
        save()
    }

    // MARK: Books

    func link(_ id: String) -> HardcoverLink? { store.links[id] }
    func isPending(_ id: String) -> Bool { store.pending[id] != nil }

    func search(_ text: String) async throws -> [HardcoverBook] {
        struct Found: Decodable {
            struct Output: Decodable {
                struct Results: Decodable {
                    struct Hit: Decodable {
                        struct Document: Decodable {
                            struct Picture: Decodable { var url: String? }
                            var id: Loose
                            var title: String?
                            var author_names: [String]?
                            var image: Picture?
                            var slug: String?
                            var release_year: Int?
                            var users_count: Int?
                        }
                        var document: Document
                    }
                    var hits: [Hit]?
                }
                var error: String?
                var results: Results?
            }
            var search: Output
        }
        let answer: Found = try await call("""
            query ($text: String!) { search(query: $text, query_type: "Book", per_page: 20, page: 1) { error results } }
            """, ["text": text])
        if let error = answer.search.error { throw HardcoverError.server(error) }
        return (answer.search.results?.hits ?? []).compactMap { hit in
            guard let id = hit.document.id.value, let title = hit.document.title else { return nil }
            return HardcoverBook(id: id, title: title, author: hit.document.author_names?.prefix(3).joined(separator: ", "),
                                 image: hit.document.image?.url, slug: hit.document.slug, year: hit.document.release_year,
                                 readers: hit.document.users_count)
        }
    }

    /// Links a book on this device, and adds it to the user's library there if it isn't in it.
    func link(_ id: String, to book: HardcoverBook, at progress: HardcoverProgress) async throws {
        struct Found: Decodable {
            struct Book: Decodable {
                struct Edition: Decodable { var id: Int; var pages: Int? }
                var pages: Int?
                var default_ebook_edition: Edition?
                var default_physical_edition: Edition?
            }
            var books: [Book]
        }
        let answer: Found = try await call("""
            query ($id: Int!) { books(where: {id: {_eq: $id}}, limit: 1) {
              pages default_ebook_edition { id pages } default_physical_edition { id pages } } }
            """, ["id": book.id])
        let found = answer.books.first
        // An edition without a length can't show how far you are.
        let edition = [found?.default_ebook_edition, found?.default_physical_edition].compactMap { $0 }.first { ($0.pages ?? 0) > 0 }
        var link = HardcoverLink(book: book, edition: edition?.id, pages: edition?.pages ?? found?.pages)
        if let entry = try await entry(for: book.id) {
            // What the user said there stays, unless they've begun it here since.
            link.sent = HardcoverProgress(status: entry.status_id == 1 ? "new" : progress.status, percent: -1, rating: progress.rating)
        }
        store.links[id] = link
        store.pending[id] = progress
        save()
        try await push(id)
    }

    func unlink(_ id: String) {
        store.links[id] = nil
        store.pending[id] = nil
        save()
    }

    /// From Lua, whenever a book is saved.
    func note(_ id: String, _ progress: HardcoverProgress) {
        guard isConnected, let link = store.links[id] else { return }
        if let sent = link.sent, sent.status == progress.status, sent.rating == progress.rating, abs(sent.percent - progress.percent) < 0.005 {
            return
        }
        guard store.pending[id] != progress else { return }
        store.pending[id] = progress
        save()
        if store.automatic { send() }
    }

    private func retry() { if store.automatic, !store.pending.isEmpty { send() } }

    /// Sends what's waiting, one book at a time.
    func send() {
        guard isConnected, !isWorking, !hasBadKey, !store.pending.isEmpty else { return }
        isWorking = true
        // Books are saved as the app leaves the screen.
        background = UIApplication.shared.beginBackgroundTask(withName: "Hardcover") { [weak self] in self?.endBackground() }
        Task {
            var tried: Set<String> = []
            while let id = store.pending.keys.first(where: { !tried.contains($0) }) {
                let progress = store.pending[id]
                do {
                    try await push(id)
                    error = nil
                } catch {
                    self.error = error.localizedDescription
                    switch error as? HardcoverError {
                    case .server: break // this book's trouble, not the next one's
                    default: tried.formUnion(store.pending.keys)
                    }
                }
                // Read on while it was being sent: once more.
                if store.pending[id] == nil || store.pending[id] == progress { tried.insert(id) }
            }
            isWorking = false
            endBackground()
        }
    }

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    // MARK: Requests

    private struct Entry: Decodable {
        struct Edition: Decodable { var id: Int?; var pages: Int? }
        struct Read: Decodable { var id: Int; var progress_pages: Int?; var edition: Edition? }
        var id: Int
        var status_id: Int?
        var edition: Edition?
        var user_book_reads: [Read]
    }

    private struct Changed: Decodable { var error: String? }

    private func entry(for book: Int) async throws -> Entry? {
        guard let user = store.userID else { throw HardcoverError.notConnected }
        struct Found: Decodable { var user_books: [Entry] }
        let answer: Found = try await call("""
            query ($user: Int!, $book: Int!) { user_books(where: {user_id: {_eq: $user}, book_id: {_eq: $book}}, limit: 1) {
              id status_id edition { id pages }
              user_book_reads(where: {finished_at: {_is_null: true}}, order_by: {id: desc}, limit: 1) {
                id progress_pages edition { id pages } } } }
            """, ["user": user, "book": book])
        return answer.user_books.first
    }

    private func change(_ name: String, _ query: String, _ values: [String: Any]) async throws {
        let answer: [String: Changed?] = try await call(query, values)
        if let error = answer[name]??.error, !error.isEmpty { throw HardcoverError.server(error) }
    }

    private func push(_ id: String) async throws {
        guard let progress = store.pending[id], let link = store.links[id] else { return }
        let sent = link.sent
        var entry = try await entry(for: link.book.id)
        if entry == nil {
            var values: [String: Any] = ["book_id": link.book.id, "status_id": progress.hardcoverStatus ?? 1]
            values["edition_id"] = link.edition
            if progress.rating > 0 { values["rating"] = progress.rating }
            try await change("insert_user_book", """
                mutation ($object: UserBookCreateInput!) { insert_user_book(object: $object) { error } }
                """, ["object": values])
            entry = try await self.entry(for: link.book.id)
        } else if let known = entry {
            var values: [String: Any] = [:]
            if sent?.status != progress.status, let status = progress.hardcoverStatus, status != known.status_id { values["status_id"] = status }
            if (sent?.rating ?? 0) != progress.rating { values["rating"] = progress.rating > 0 ? progress.rating : NSNull() }
            if !values.isEmpty {
                try await change("update_user_book", """
                    mutation ($id: Int!, $object: UserBookUpdateInput!) { update_user_book(id: $id, object: $object) { error } }
                    """, ["id": known.id, "object": values])
                if values["status_id"] != nil { entry = try await self.entry(for: link.book.id) }
            }
        }
        if let entry, entry.status_id == 2, progress.status == "reading" { try await pushPage(progress, entry, link) }
        // It may have been unlinked, or read further, while this was on its way.
        guard store.links[id]?.book.id == link.book.id else { return }
        store.links[id]?.sent = progress
        if store.pending[id] == progress { store.pending[id] = nil }
        save()
    }

    private func pushPage(_ progress: HardcoverProgress, _ entry: Entry, _ link: HardcoverLink) async throws {
        let read = entry.user_book_reads.first
        guard let pages = [read?.edition?.pages, entry.edition?.pages, link.pages].compactMap({ $0 }).first(where: { $0 > 1 }) else { return }
        // The last page would mark it as read, which is for the user to say.
        let page = min(pages - 1, Int((progress.percent * Double(pages)).rounded()))
        guard page > 0, page != read?.progress_pages else { return }
        if let read {
            try await change("update_user_book_read", """
                mutation ($id: Int!, $object: DatesReadInput!) { update_user_book_read(id: $id, object: $object) { error } }
                """, ["id": read.id, "object": ["progress_pages": page]])
        } else {
            var values: [String: Any] = ["progress_pages": page, "started_at": Date.now.formatted(.iso8601.year().month().day())]
            values["edition_id"] = entry.edition?.id ?? link.edition
            try await change("insert_user_book_read", """
                mutation ($id: Int!, $object: DatesReadInput!) { insert_user_book_read(user_book_id: $id, user_book_read: $object) { error } }
                """, ["id": entry.id, "object": values])
        }
    }

    private func call<Answer: Decodable>(_ query: String, _ variables: [String: Any]) async throws -> Answer {
        guard let key = HardcoverKey.load() else { throw HardcoverError.notConnected }
        do {
            return try await HardcoverAPI.call(query, variables, key: key)
        } catch HardcoverError.badKey {
            hasBadKey = true
            throw HardcoverError.badKey
        }
    }
}

/// A number the search sends as text.
private struct Loose: Decodable {
    var value: Int?
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        value = (try? container.decode(Int.self)) ?? (try? container.decode(String.self)).flatMap(Int.init)
    }
}

private enum HardcoverAPI {
    private static let endpoint: URL = {
        #if targetEnvironment(simulator)
        if let test = UserDefaults.standard.string(forKey: "hardcover_test_api"), let url = URL(string: test) { return url }
        #endif
        return URL(string: "https://api.hardcover.app/v1/graphql")!
    }()

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30 // the most a query may take there
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    /// The key is for this address alone.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    private struct Answer<Content: Decodable>: Decodable {
        struct Problem: Decodable { var message: String }
        var data: Content?
        var errors: [Problem]?
    }

    @MainActor static func call<Content: Decodable>(_ query: String, _ variables: [String: Any] = [:], key: String) async throws -> Content {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("KOReader for iOS", forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw HardcoverError.offline
        }
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: break
        case 401: throw HardcoverError.badKey
        case 403: throw HardcoverError.missingPermission
        case 408, 429, 503: throw HardcoverError.busy
        case let status: throw HardcoverError.server("Hardcover answered with an error (\(status)).")
        }
        do {
            let answer = try JSONDecoder().decode(Answer<Content>.self, from: data)
            if let content = answer.data { return content }
            throw HardcoverError.server(answer.errors?.first?.message ?? "Hardcover’s answer was empty.")
        } catch let error as DecodingError {
            NSLog("hardcover: %@", String(describing: error))
            throw HardcoverError.server("KOReader doesn’t understand Hardcover’s answer.")
        }
    }
}

private enum HardcoverKey {
    private static let query: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword, kSecAttrService: "hardcover.app", kSecAttrAccount: "key",
    ]

    static func save(_ key: String) -> Bool {
        delete()
        var values = query
        values[kSecValueData] = Data(key.utf8)
        values[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(values as CFDictionary, nil) == errSecSuccess
    }

    static func load() -> String? {
        var values = query
        values[kSecReturnData] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(values as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete() { SecItemDelete(query as CFDictionary) }
}

/// A book was saved: how far it is, its status and rating.
@_cdecl("ko_ios_hardcover_note")
public func ko_ios_hardcover_note(_ id: UnsafePointer<CChar>, _ status: UnsafePointer<CChar>, _ percent: Double, _ rating: Int32) {
    let id = String(cString: id)
    let progress = HardcoverProgress(status: String(cString: status), percent: min(max(percent, 0), 1), rating: Int(rating))
    DispatchQueue.main.async { Hardcover.shared.note(id, progress) }
}

// MARK: - Account

struct HardcoverSettingsView: View {
    @Bindable private var hardcover = Hardcover.shared
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var problem: String?
    @State private var isConnecting = false
    @State private var isLeaving = false

    var body: some View {
        NavigationStack {
            Form {
                if hardcover.isConnected { account } else { connect }
            }
            .navigationTitle("Hardcover")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private var connect: some View {
        Section {
            Text("Keep your Hardcover library up to date with what you read here: status, progress and rating.")
            Link(destination: Hardcover.keyPage) { Label("Make a Key on Hardcover", systemImage: "key") }
        } footer: {
            Text("The page opens with the right permissions checked. Create the key, copy it and paste it below.")
        }
        Section {
            SecureField("Key", text: $key)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button { connectNow() } label: {
                HStack {
                    Text("Connect")
                    if isConnecting { Spacer(); ProgressView() }
                }
            }
            .disabled(key.isEmpty || isConnecting)
        } footer: {
            if let problem {
                Text(problem).foregroundStyle(.red)
            } else {
                Text("The key stays in this device’s keychain. Only books you add to Hardcover from their page in the library are ever sent.")
            }
        }
    }

    @ViewBuilder
    private var account: some View {
        Section {
            LabeledContent("Account", value: hardcover.username ?? "Connected")
            LabeledContent("Linked Books", value: hardcover.linkCount.formatted())
        } footer: {
            Text("To link a book, open its page in the library and choose Add to Hardcover.")
        }
        Section {
            Toggle("Update as I Read", isOn: $hardcover.isAutomatic)
            if hardcover.pendingCount > 0 {
                Button { hardcover.send() } label: {
                    LabeledContent {
                        if hardcover.isWorking { ProgressView() } else { Text(hardcover.pendingCount, format: .number) }
                    } label: { Text("Update Now") }
                }
                .disabled(hardcover.isWorking)
            }
        } footer: {
            if let error = hardcover.error {
                Text(error).foregroundStyle(.red)
            } else {
                Text("Linked books are updated when you close them or leave the app.")
            }
        }
        Section {
            Button("Disconnect", role: .destructive) { isLeaving = true }
                .confirmationDialog("Disconnect from Hardcover?", isPresented: $isLeaving, titleVisibility: .visible) {
                    Button("Disconnect", role: .destructive) { hardcover.disconnect() }
                } message: {
                    Text("The key and the links to your books are removed from this device. Your Hardcover library stays as it is.")
                }
        }
    }

    private func connectNow() {
        isConnecting = true
        problem = nil
        Task {
            do {
                try await hardcover.connect(key)
                key = ""
            } catch {
                problem = error.localizedDescription
            }
            isConnecting = false
        }
    }
}

// MARK: - On a book's page

struct HardcoverRow: View {
    let id: String
    let title: String
    let author: String?
    let isbn: String?
    let progress: HardcoverProgress
    private let hardcover = Hardcover.shared
    @State private var isSearching = false

    var body: some View {
        if hardcover.isConnected {
            Group {
                if let link = hardcover.link(id) {
                    Menu {
                        if let url = link.book.url { Link(destination: url) { Label("View on Hardcover", systemImage: "safari") } }
                        if hardcover.isPending(id) {
                            Button("Update Now", systemImage: "arrow.clockwise") { hardcover.send() }
                        }
                        Button("Choose Another Book…", systemImage: "magnifyingglass") { isSearching = true }
                        Button("Unlink", systemImage: "minus.circle", role: .destructive) { hardcover.unlink(id) }
                    } label: {
                        LabeledContent("Hardcover") {
                            Text(hardcover.isPending(id) ? "Waiting to update" : "Up to date")
                            Image(systemName: "chevron.up.chevron.down").imageScale(.small)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                } else {
                    Button("Add to Hardcover…", systemImage: "plus") { isSearching = true }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.subheadline)
            .sheet(isPresented: $isSearching) {
                HardcoverSearchView(id: id, title: title, author: author, isbn: isbn, progress: progress)
            }
        }
    }
}

private struct HardcoverSearchView: View {
    let id: String
    let title: String
    let author: String?
    let isbn: String?
    let progress: HardcoverProgress
    private let hardcover = Hardcover.shared
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var found: [HardcoverBook]?
    @State private var problem: String?
    @State private var linking: Int?
    /// Counts searches: one that's overtaken by the next has nothing to say.
    @State private var latest = 0

    var body: some View {
        NavigationStack {
            List {
                if let problem, found != nil { Text(problem).foregroundStyle(.red) }
                ForEach(found ?? []) { book in
                    Button { link(book) } label: { row(book) }
                        .buttonStyle(.plain)
                        .disabled(linking != nil)
                }
            }
            .listStyle(.plain)
            .overlay {
                if let found {
                    if found.isEmpty { ContentUnavailableView.search(text: query) }
                } else if let problem {
                    ContentUnavailableView("Can’t Search Hardcover", systemImage: "wifi.exclamationmark", description: Text(problem))
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("Which Book Is It?")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Title, author or ISBN")
            .autocorrectionDisabled()
            .onSubmit(of: .search) { Task { await search([query]) } }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .task {
            query = [title, author].compactMap { $0 }.joined(separator: " ")
            await search([isbn, query, title].compactMap { $0 })
        }
    }

    private func row(_ book: HardcoverBook) -> some View {
        HStack(spacing: 14) {
            CatalogCover(entry: CatalogEntry(id: book.id, title: book.title, author: book.author, thumbnail: book.image), width: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(book.title).font(.headline).lineLimit(2)
                if let author = book.author, !author.isEmpty { Text(author).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                Text([book.year.map { String($0) }, book.readers.map { "\($0.formatted()) readers" }].compactMap { $0 }.joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if linking == book.id { ProgressView() }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    /// The first of these to find anything: a book's number, then its names.
    private func search(_ texts: [String]) async {
        latest += 1
        let number = latest
        found = nil
        problem = nil
        do {
            var books: [HardcoverBook] = []
            for text in texts where books.isEmpty && !text.trimmingCharacters(in: .whitespaces).isEmpty {
                books = try await hardcover.search(text)
                guard number == latest else { return }
            }
            found = books
        } catch {
            guard number == latest else { return }
            problem = error.localizedDescription
        }
    }

    private func link(_ book: HardcoverBook) {
        linking = book.id
        problem = nil
        Task {
            do {
                try await hardcover.link(id, to: book, at: progress)
                dismiss()
            } catch {
                problem = error.localizedDescription
            }
            linking = nil
        }
    }
}
