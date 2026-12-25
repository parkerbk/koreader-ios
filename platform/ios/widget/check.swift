// Checks for WidgetShelf.swift, run on the Mac by check-widget.sh.
import Foundation

@main
enum Check {
    nonisolated(unsafe) static var failures = 0
    static func expect(_ ok: Bool, _ what: String) {
        if !ok { failures += 1; print("FAILED:", what) }
    }

    static func main() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "widget-check-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? files.removeItem(at: root) }
        let folder = root.appending(path: "Shelf", directoryHint: .isDirectory)

        // The file: missing, written, damaged.
        expect(WidgetShelf.load(from: nil) == .empty, "no App Group")
        expect(WidgetShelf.load(from: folder) == .empty, "missing file")
        let odd = "Books/Ōoku & \"Friends\" #2 – 100%? 📚.epub"
        let shelf = WidgetShelf(books: [.init(id: odd, title: "Ōoku", author: nil, percent: 0.5)], seconds: 600, goal: 20, day: "2026-12-25")
        try shelf.save(to: folder)
        expect(WidgetShelf.load(from: folder) == shelf, "comes back the same")
        try Data("{\"books\": [{".utf8).write(to: folder.appending(path: "shelf.json"))
        expect(WidgetShelf.load(from: folder) == .empty, "damaged file")

        // Percent limits.
        for (given, wanted) in [(1.7, 1.0), (-1, 0), (.nan, 0), (.infinity, 0), (0.3, 0.3)] {
            expect(WidgetShelf.Book(id: "a", title: "A", percent: given).percent == wanted, "percent \(given)")
        }
        let wild = try JSONDecoder().decode(WidgetShelf.Book.self, from: Data(#"{"id":"a","title":"A","percent":9}"#.utf8))
        expect(wild.percent == 1, "percent from a file")

        // Reading moves a book to the top, once, and keeps its author.
        var row = WidgetShelf(books: ["a", "b", "c", "d"].map { .init(id: $0, title: $0, author: "by \($0)", percent: 0) })
        row = row.reading(.init(id: "c", title: "C", percent: 0.9))
        expect(row.books.map(\.id) == ["c", "a", "b", "d"] && row.books[0].author == "by c" && row.books[0].percent == 0.9, "to the top")
        row = row.reading(.init(id: "e", title: "E", percent: 0))
        expect(row.books.map(\.id) == ["e", "c", "a", "b"], "no more than four")

        // Today.
        let noon = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 12))!
        expect(shelf.minutes(on: noon) == 10 && shelf.goalPart(on: noon) == 0.5, "minutes today")
        expect(shelf.minutes(on: noon.addingTimeInterval(86_400)) == 0, "a new day starts at nothing")
        expect(WidgetShelf(seconds: .nan, goal: 0, day: "2026-12-25").goalPart(on: noon) == 0, "odd numbers")

        // Links.
        let documents = root.appending(path: "Documents", directoryHint: .isDirectory)
        let book = documents.appending(path: odd)
        try files.createDirectory(at: book.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: book)
        try Data().write(to: root.appending(path: "secret.epub"))
        try files.createSymbolicLink(at: documents.appending(path: "Books/away.epub"), withDestinationURL: root.appending(path: "secret.epub"))
        func opened(_ id: String) -> URL? {
            WidgetShelf.Book(id: id, title: "", percent: 0).link.flatMap { WidgetShelf.book(from: $0, documents: documents) }
        }
        expect(opened(odd)?.lastPathComponent == book.lastPathComponent, "opens a book with an odd name")
        expect(opened("Books/gone.epub") == nil, "a book deleted since")
        expect(opened("../secret.epub") == nil && opened("Books/../../secret.epub") == nil, "outside Documents")
        expect(opened("Books/away.epub") == nil, "a link out of Documents")
        expect(opened("Books") == nil && opened("") == nil, "a folder, or nothing")
        for link in ["https://open/?book=a", "koreader://continue", "koreader://open", "koreader://open?other=a"] {
            expect(WidgetShelf.book(from: URL(string: link)!, documents: documents) == nil, link)
        }

        print(failures == 0 ? "Widget checks passed." : "\(failures) widget checks failed.")
        exit(failures == 0 ? 0 : 1)
    }
}
