//
// IncomingFiles.swift
//
// Books opened from Files, Mail, Safari or a share sheet: copied into the
// library, then handed to frontend/ui/incomingfiles.lua.
//

import UIKit

@MainActor
private final class IncomingFiles {
    static let shared = IncomingFiles()

    /// What came before Lua was ready, such as the file the app was launched with.
    private var waiting: [URL] = []
    private var folder: URL?
    private var formats: Set<String> = []

    func start(folder: URL, formats: Set<String>) {
        self.folder = folder
        self.formats = formats
        let urls = waiting
        waiting = []
        urls.forEach(open)
    }

    func open(_ url: URL) {
        guard let folder else {
            waiting.append(url)
            return
        }
        if url.scheme == "koreader", url.host() == "open" {
            // A book in the widget. One that's gone since leaves the library showing.
            if let book = WidgetShelf.book(from: url, documents: .documentsDirectory),
               formats.contains(book.pathExtension.lowercased()) {
                postScreenEvent("incoming", "book", ["path": book.path])
            }
            return
        }
        guard url.isFileURL else {
            postScreenEvent("incoming", "link", ["url": url.absoluteString])
            return
        }
        let documents = URL.documentsDirectory.resolvingSymlinksInPath().path + "/"
        let path = url.resolvingSymlinksInPath().path
        let isInbox = path.hasPrefix(documents + "Inbox/")
        if path.hasPrefix(documents), !isInbox, formats.contains(url.pathExtension.lowercased()) {
            postScreenEvent("incoming", "book", ["path": path])
            return
        }
        let formats = formats
        DispatchQueue.global(qos: .userInitiated).async {
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let copy = try copyBook(url, into: folder, formats: formats)
                // iOS put this copy here for us, and leaves it to us to clear up.
                if isInbox { try? FileManager.default.removeItem(at: url) }
                postScreenEvent("incoming", "book", ["path": copy.path, "is_new": true])
            } catch {
                postScreenEvent("incoming", "failed", [
                    "name": url.lastPathComponent,
                    "reason": error is NotABook ? "format" : error.localizedDescription,
                ])
            }
        }
    }
}

/// Waits for Lua if it isn't up yet.
@MainActor
func openIncoming(_ url: URL) { IncomingFiles.shared.open(url) }

@_cdecl("ko_ios_open_url")
func ko_ios_open_url(_ url: NSURL) {
    let url = url as URL
    MainActor.assumeIsolated { IncomingFiles.shared.open(url) }
}

/// `formats` is a list of file extensions with spaces between.
@_cdecl("ko_ios_incoming_start")
public func ko_ios_incoming_start(_ folder: UnsafePointer<CChar>, _ formats: UnsafePointer<CChar>) {
    let folder = URL(fileURLWithPath: String(cString: folder), isDirectory: true)
    let formats = Set(String(cString: formats).split(separator: " ").map(String.init))
    MainActor.assumeIsolated { IncomingFiles.shared.start(folder: folder, formats: formats) }
}
