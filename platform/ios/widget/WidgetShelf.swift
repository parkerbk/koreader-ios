//
// WidgetShelf.swift
//
// What the Continue Reading widget shows. The app writes it to the App Group
// (see WidgetFeed.swift), the widget only reads it.
//

import CryptoKit
import Foundation

struct WidgetShelf: Codable, Equatable {
    struct Book: Codable, Equatable, Identifiable {
        /// The path inside Documents: the folder before that changes when the app is updated.
        let id: String
        var title: String
        var author: String?
        var percent: Double

        init(id: String, title: String, author: String? = nil, percent: Double?) {
            self.id = id
            self.title = title
            self.author = author
            self.percent = Self.inRange(percent)
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            self.init(id: try values.decode(String.self, forKey: .id), title: try values.decode(String.self, forKey: .title),
                      author: try values.decodeIfPresent(String.self, forKey: .author),
                      percent: try values.decodeIfPresent(Double.self, forKey: .percent))
        }

        static func inRange(_ percent: Double?) -> Double {
            guard let percent, percent.isFinite else { return 0 }
            return min(max(percent, 0), 1)
        }

        /// The small copy of its cover, next to the shelf's file.
        var coverName: String {
            let digest = SHA256.hash(data: Data(id.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
            return "cover-\(digest).jpg"
        }

        var link: URL? {
            var parts = URLComponents()
            parts.scheme = "koreader"
            parts.host = "open"
            parts.queryItems = [URLQueryItem(name: "book", value: id)]
            return parts.url
        }
    }

    static let group = "group.com.bparker2003.koreaderios"
    static let limit = 4

    /// The books being read, the last one first.
    var books: [Book] = []
    /// Read on `day`, and what the reader aims for in minutes.
    var seconds: Double = 0
    var goal = 20
    var day = ""

    static let empty = WidgetShelf()
    static var folder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appending(path: "Shelf", directoryHint: .isDirectory)
    }

    // MARK: File

    /// Nothing to show is better than an error: a missing or damaged file is an empty shelf.
    static func load(from folder: URL?) -> WidgetShelf {
        guard let folder, let data = try? Data(contentsOf: folder.appending(path: "shelf.json")),
              let shelf = try? JSONDecoder().decode(WidgetShelf.self, from: data) else { return .empty }
        return shelf
    }

    func save(to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: folder.appending(path: "shelf.json"), options: .atomic)
    }

    // MARK: Reading

    /// The same shelf with this book on top, where it is now.
    func reading(_ book: Book) -> WidgetShelf {
        var shelf = self
        var book = book
        if let old = books.first(where: { $0.id == book.id }) { book.author = book.author ?? old.author }
        shelf.books = Array(([book] + books.filter { $0.id != book.id }).prefix(Self.limit))
        return shelf
    }

    /// Minutes read on the day of `date`: yesterday's don't count for today.
    func minutes(on date: Date) -> Int {
        day == Self.dayName(date) && seconds.isFinite ? Int(min(max(seconds, 0), 86_400) / 60) : 0
    }

    func goalPart(on date: Date) -> Double {
        min(Double(minutes(on: date)) / Double(max(goal, 1)), 1)
    }

    static func dayName(_ date: Date, in zone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    // MARK: Links

    /// The book a widget's link names, if it's a file inside Documents.
    static func book(from url: URL, documents: URL) -> URL? {
        guard url.scheme == "koreader", url.host() == "open",
              let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "book" })?.value,
              !id.isEmpty, !id.contains("\0") else { return nil }
        let root = documents.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let file = documents.appending(path: id).resolvingSymlinksInPath().standardizedFileURL
        var isFolder: ObjCBool = false
        guard file.path.hasPrefix(root), FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder),
              !isFolder.boolValue else { return nil }
        return file
    }
}
