//
// ReadingIntents.swift
//
// Siri, Shortcuts and Spotlight: carry on reading, or open a book. They hand over
// to Lua the way files from other apps do (see IncomingFiles.swift).
//

import AppIntents
import CoreSpotlight

/// A book on this device. Shortcuts keep the id, so it's the path inside
/// Documents: the folder before that changes when the app is updated.
struct BookEntity: IndexedEntity, Codable, Hashable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Book"
    static let defaultQuery = BookQuery()

    let id: String
    let title: String
    let author: String?
    let cover: String?
    let opened: Double?

    var url: URL { URL.documentsDirectory.appending(path: id) }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: author.map { "\($0)" },
                              image: cover.map { DisplayRepresentation.Image(url: URL(fileURLWithPath: $0)) }
                                  ?? DisplayRepresentation.Image(systemName: "book.closed"))
    }

    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = defaultAttributeSet
        attributes.displayName = title
        attributes.contentDescription = author
        attributes.authorNames = author.map { [$0] }
        attributes.thumbnailURL = cover.map { URL(fileURLWithPath: $0) }
        return attributes
    }
}

struct BookQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [BookEntity] {
        let wanted = Set(identifiers)
        return BookIndex.load().filter { wanted.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [BookEntity] {
        BookIndex.load().filter {
            $0.title.localizedStandardContains(string) || $0.author?.localizedStandardContains(string) == true
        }
    }

    /// The ones read last.
    func suggestedEntities() async throws -> [BookEntity] {
        Array(BookIndex.load().filter { $0.opened != nil }.sorted { $0.opened! > $1.opened! }.prefix(20))
    }
}

/// The library as Siri and Shortcuts see it, also when Lua isn't running.
enum BookIndex {
    private static let file = URL.applicationSupportDirectory.appending(path: "books.json")
    /// One update at a time, the last one last.
    private static let queue = DispatchQueue(label: "books.index", qos: .utility)

    static func load() -> [BookEntity] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([BookEntity].self, from: data)) ?? []
    }

    static func update(_ books: [LibraryBook]) {
        let documents = URL.documentsDirectory.path + "/"
        let resolved = URL.documentsDirectory.resolvingSymlinksInPath().path + "/"
        let entities = books.filter(\.isHere).compactMap { book -> BookEntity? in
            guard let root = [documents, resolved].first(where: book.path.hasPrefix) else { return nil }
            return BookEntity(id: String(book.path.dropFirst(root.count)), title: book.title, author: book.author,
                              cover: book.cover, opened: book.opened)
        }
        queue.async {
            let old = Dictionary(load().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let changed = entities.filter { old[$0.id] != $0 }
            let gone = Set(old.keys).subtracting(entities.map(\.id))
            guard !changed.isEmpty || !gone.isEmpty else { return }
            do {
                try FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
                try JSONEncoder().encode(entities).write(to: file, options: .atomic)
            } catch {
                NSLog("books index: %@", error.localizedDescription)
                return
            }
            let done = DispatchSemaphore(value: 0)
            Task {
                defer { done.signal() }
                do {
                    let index = CSSearchableIndex.default()
                    try await index.deleteAppEntities(identifiedBy: Array(gone), ofType: BookEntity.self)
                    try await index.indexAppEntities(changed)
                } catch {
                    NSLog("books in Spotlight: %@", error.localizedDescription)
                }
            }
            done.wait()
        }
    }
}

struct ContinueReadingIntent: AppIntent {
    static let title: LocalizedStringResource = "Continue Reading"
    static let description = IntentDescription("Opens the book you read last, where you left off.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        openIncoming(URL(string: "koreader://continue")!)
        return .result()
    }
}

struct OpenBookIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Book"
    static let description = IntentDescription("Opens a book from your library.")

    @Parameter(title: "Book") var target: BookEntity

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$target)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard FileManager.default.fileExists(atPath: target.url.path) else { throw BookIsGone() }
        openIncoming(target.url)
        return .result()
    }
}

struct BookIsGone: Error, CustomLocalizedStringResourceConvertible {
    var localizedStringResource: LocalizedStringResource { "That book isn’t on this device anymore." }
}

struct ReadingShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ContinueReadingIntent(),
                    phrases: ["Continue reading in \(.applicationName)", "Open my book in \(.applicationName)"],
                    shortTitle: "Continue Reading", systemImageName: "book")
        AppShortcut(intent: OpenBookIntent(),
                    phrases: ["Open a book in \(.applicationName)"],
                    shortTitle: "Open Book", systemImageName: "books.vertical")
    }
}
