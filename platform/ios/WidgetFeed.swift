//
// WidgetFeed.swift
//
// Keeps the Continue Reading widget up to date: the books being read, small
// copies of their covers, and today's minutes. Written when the library changes,
// and when the app goes to the background with a book open.
//

import ImageIO
import UIKit
import UniformTypeIdentifiers
import WidgetKit

enum WidgetFeed {
    /// One update at a time, the last one last.
    private static let queue = DispatchQueue(label: "widget.feed", qos: .utility)
    private static let coverPixels = 360

    private static func id(_ path: String) -> String? {
        let documents = URL.documentsDirectory
        let roots = [documents.path + "/", documents.resolvingSymlinksInPath().path + "/"]
        return roots.first(where: path.hasPrefix).map { String(path.dropFirst($0.count)) }
    }

    /// `reading` is in the order they were read, the last one first.
    static func update(reading: [LibraryBook], today: ReadingToday?) {
        let now = WidgetShelf.dayName(.now)
        let books = reading.lazy.filter(\.isHere).compactMap { book in
            id(book.path).map { (WidgetShelf.Book(id: $0, title: book.title, author: book.author, percent: book.percent), book.cover) }
        }.prefix(WidgetShelf.limit)
        let picked = Array(books)
        queue.async {
            guard let folder = WidgetShelf.folder else { return }
            let old = WidgetShelf.load(from: folder)
            var shelf = WidgetShelf(books: picked.map(\.0), seconds: today?.seconds ?? 0, goal: today?.goal ?? old.goal, day: now)
            if today == nil, old.day == now { shelf.seconds = old.seconds }
            var coversChanged = false
            for (book, cover) in picked where copyCover(cover, for: book, to: folder) { coversChanged = true }
            save(shelf, over: old, in: folder, force: coversChanged)
            clearCovers(except: Set(shelf.books.map(\.coverName)), in: folder)
        }
    }

    /// Where the open book is now. Finishes before it returns: iOS may stop the app right after.
    static func reading(path: String, title: String, percent: Double, seconds: Double, goal: Int) {
        guard let id = id(path) else { return }
        queue.sync {
            guard let folder = WidgetShelf.folder else { return }
            let old = WidgetShelf.load(from: folder)
            var shelf = old.reading(.init(id: id, title: title, percent: percent))
            (shelf.seconds, shelf.goal, shelf.day) = (seconds, goal, WidgetShelf.dayName(.now))
            save(shelf, over: old, in: folder)
        }
    }

    private static func save(_ shelf: WidgetShelf, over old: WidgetShelf, in folder: URL, force: Bool = false) {
        guard shelf != old || force else { return }
        do {
            try shelf.save(to: folder)
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            NSLog("widget: %@", error.localizedDescription)
        }
    }

    /// A widget has about 30 MB for everything, so it gets small ones. True if it changed.
    private static func copyCover(_ path: String?, for book: WidgetShelf.Book, to folder: URL) -> Bool {
        let files = FileManager.default
        let target = folder.appending(path: book.coverName)
        func changed(_ path: String) -> Date? { (try? files.attributesOfItem(atPath: path))?[.modificationDate] as? Date }
        let copied = changed(target.path)
        guard let path, let original = changed(path) else {
            guard copied != nil else { return false }
            try? files.removeItem(at: target)
            return true
        }
        if let copied, copied >= original { return false }
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: coverPixels,
              ] as CFDictionary),
              let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.8) else { return false }
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: target, options: .atomic)
            return true
        } catch {
            NSLog("widget cover: %@", error.localizedDescription)
            return false
        }
    }

    private static func clearCovers(except names: Set<String>, in folder: URL) {
        let files = FileManager.default
        for name in (try? files.contentsOfDirectory(atPath: folder.path)) ?? []
        where name.hasPrefix("cover-") && !names.contains(name) {
            try? files.removeItem(at: folder.appending(path: name))
        }
    }
}

/// From readernativebars.lua, when the app goes to the background with a book open.
@_cdecl("ko_ios_widget_reading")
public func ko_ios_widget_reading(_ path: UnsafePointer<CChar>, _ title: UnsafePointer<CChar>, _ percent: Double,
                                  _ seconds: Double, _ goal: Int32) {
    WidgetFeed.reading(path: String(cString: path), title: String(cString: title), percent: percent,
                       seconds: seconds, goal: Int(goal))
}
