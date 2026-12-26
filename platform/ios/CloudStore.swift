//
// CloudStore.swift
//
// Moves files between this device and the app's iCloud Drive folder, for
// frontend/cloudsync.lua, which decides what to sync and how to merge it.
//
//     Books/…                 the books
//     Sync/<book>/<device>.json, cover.jpg    each device's own state
//     Sync/<book>/custom-<md5>.jpg            a cover the user chose, never changed
//
// Lua never touches the iCloud folder. It works on a local mirror of Sync:
// this device's files go up from there, and the others' come down to it. Books
// are copied: the one KOReader opens stays in the app's own folder, so nothing
// is lost by signing out, and the copy in iCloud keeps no space on the device.
//
// In the simulator, KO_CLOUD_DIR names a plain folder to use in place of
// iCloud, so two simulators can sync with each other.
//

import Foundation
import Network
import UIKit

private struct CloudFile {
    let path: String // relative to the container's Documents
    let url: URL
    var modified: Date
    var size: Int
    var isHere: Bool
    var isUploaded: Bool
    var progress: Double? // of a transfer, 0...1
}

final class CloudStore: NSObject, @unchecked Sendable {
    static let shared = CloudStore()

    /// Everything below is only used on this queue.
    private let work = DispatchQueue(label: "cloud", qos: .utility)
    /// Copies wait for the network, one at a time.
    private let transfers = DispatchQueue(label: "cloud.transfers", qos: .utility)
    private let monitor = NWPathMonitor()

    private var mirror: URL?
    private var device = ""
    private var root: URL?
    private var isFolder = false
    private var files: [String: CloudFile] = [:]
    private var lastStatus = ""
    private var busy: Set<String> = [] // books being copied, by iCloud path
    private var isExpensive = false
    private var query: NSMetadataQuery? // main queue
    private var timer: DispatchSourceTimer?

    func start(mirror: URL, device: String) {
        monitor.pathUpdateHandler = { [weak self] path in self?.isExpensive = path.isExpensive }
        monitor.start(queue: work)
        NotificationCenter.default.addObserver(self, selector: #selector(accountChanged),
                                               name: .NSUbiquityIdentityDidChange, object: nil)
        work.async {
            self.mirror = mirror
            self.device = device
            self.connect()
        }
    }

    @objc private func accountChanged() {
        work.async { self.connect() }
    }

    private func connect() {
        root = nil
        files = [:]
        timer?.cancel()
        DispatchQueue.main.async { self.query?.stop(); self.query = nil }
        #if targetEnvironment(simulator)
        if let folder = ProcessInfo.processInfo.environment["KO_CLOUD_DIR"] {
            guard isSameAccount((ProcessInfo.processInfo.environment["KO_CLOUD_ACCOUNT"] ?? "") as NSString) else {
                report(state: "other_account")
                return
            }
            root = URL(fileURLWithPath: folder, isDirectory: true)
            isFolder = true
            let timer = DispatchSource.makeTimerSource(queue: work)
            timer.schedule(deadline: .now(), repeating: 2)
            timer.setEventHandler { [weak self] in self?.scanFolder() }
            timer.resume()
            self.timer = timer
            return
        }
        #endif
        guard let token = FileManager.default.ubiquityIdentityToken else {
            report(state: "signed_out")
            return
        }
        // Slow the first time, and nil when this build has no iCloud entitlement.
        guard let container = FileManager.default.url(forUbiquityContainerIdentifier: nil) else {
            report(state: "unavailable")
            return
        }
        guard isSameAccount(token) else {
            report(state: "other_account")
            return
        }
        root = container.appendingPathComponent("Documents", isDirectory: true)
        DispatchQueue.main.async { self.startQuery() }
    }

    private var accountFile: URL? { mirror?.appendingPathComponent("account") }

    /// Whether the mirror belongs to the signed-in account. With another one,
    /// nothing moves either way until the user says so: the reading of two
    /// people must not mix.
    private func isSameAccount(_ token: any NSCoding & NSObjectProtocol) -> Bool {
        guard let accountFile else { return false }
        if FileManager.default.fileExists(atPath: accountFile.path) {
            guard let data = try? Data(contentsOf: accountFile),
                  let coder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return false }
            coder.requiresSecureCoding = false // Apple doesn't say what class a token is
            return token.isEqual(coder.decodeObject(forKey: NSKeyedArchiveRootObjectKey))
        }
        guard let data = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: false),
              (try? data.write(to: accountFile, options: .atomic)) != nil else { return false }
        return true
    }

    /// Asked again right before anything is copied: a transfer can wait for long.
    private func checkAccount() throws {
        #if targetEnvironment(simulator)
        if isFolder { return }
        #endif
        guard let token = FileManager.default.ubiquityIdentityToken, isSameAccount(token) else {
            throw CocoaError(.ubiquitousFileUnavailable)
        }
    }

    /// The user wants to sync with the account that's signed in now: what came
    /// from the other one goes, and this device's own state is written anew.
    func useThisAccount() {
        work.async {
            guard let mirror = self.mirror, let accountFile = self.accountFile else { return }
            let sync = mirror.appendingPathComponent("Sync", isDirectory: true)
            do {
                let files = FileManager.default
                if files.fileExists(atPath: sync.path) { try files.removeItem(at: sync) }
                try files.createDirectory(at: sync, withIntermediateDirectories: true)
                if files.fileExists(atPath: accountFile.path) { try files.removeItem(at: accountFile) }
            } catch {
                NSLog("cloud: can't change accounts: %@", error.localizedDescription)
                return
            }
            postScreenEvent("cloud", "new_account")
            self.connect()
        }
    }

    // MARK: What's in iCloud

    private func startQuery() {
        query?.stop()
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        query.predicate = NSPredicate(format: "%K LIKE '*'", NSMetadataItemFSNameKey)
        query.notificationBatchingInterval = 1
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(queryChanged), name: name, object: query)
        }
        query.start()
        self.query = query
    }

    @objc private func queryChanged() {
        guard let query else { return }
        query.disableUpdates()
        let items = (0..<query.resultCount).compactMap { query.result(at: $0) as? NSMetadataItem }
        let found: [(URL, Date, Int, Bool, Bool, Double?)] = items.compactMap { item in
            guard let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL else { return nil }
            let value = { (key: String) in item.value(forAttribute: key) }
            let isUploading = value(NSMetadataUbiquitousItemIsUploadingKey) as? Bool ?? false
            let isDownloading = value(NSMetadataUbiquitousItemIsDownloadingKey) as? Bool ?? false
            let percent = value(isUploading ? NSMetadataUbiquitousItemPercentUploadedKey
                                            : NSMetadataUbiquitousItemPercentDownloadedKey) as? Double
            return (url,
                    value(NSMetadataItemFSContentChangeDateKey) as? Date ?? .distantPast,
                    value(NSMetadataItemFSSizeKey) as? Int ?? 0,
                    value(NSMetadataUbiquitousItemDownloadingStatusKey) as? String
                        == NSMetadataUbiquitousItemDownloadingStatusCurrent,
                    value(NSMetadataUbiquitousItemIsUploadedKey) as? Bool ?? false,
                    isUploading || isDownloading ? percent.map { $0 / 100 } : nil)
        }
        query.enableUpdates()
        work.async {
            guard let root = self.root else { return }
            var files: [String: CloudFile] = [:]
            for (url, modified, size, isHere, isUploaded, progress) in found {
                guard let path = Self.path(of: url, in: root) else { continue }
                files[path] = CloudFile(path: path, url: url, modified: modified, size: size,
                                        isHere: isHere, isUploaded: isUploaded, progress: progress)
            }
            self.update(files)
        }
    }

    private func scanFolder() {
        guard let root else { return }
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        var files: [String: CloudFile] = [:]
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys))
        while let url = enumerator?.nextObject() as? URL {
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let path = Self.path(of: url, in: root) else { continue }
            files[path] = CloudFile(path: path, url: url, modified: values.contentModificationDate ?? .distantPast,
                                    size: values.fileSize ?? 0, isHere: true, isUploaded: true)
        }
        update(files)
    }

    /// A file's path within the container, or nil if it's not in it, or is hidden.
    private static func path(of url: URL, in root: URL) -> String? {
        let base = root.resolvingSymlinksInPath().pathComponents
        let parts = url.resolvingSymlinksInPath().pathComponents
        guard parts.count > base.count, Array(parts.prefix(base.count)) == base else { return nil }
        let inside = parts.dropFirst(base.count)
        guard !inside.contains(where: { $0.hasPrefix(".") }) else { return nil }
        return inside.joined(separator: "/")
    }

    private func update(_ files: [String: CloudFile]) {
        self.files = files
        pullStates()
        pushStates()
        // What's in iCloud needs no second copy here.
        if !isFolder {
            for file in files.values where file.path.hasPrefix("Books/") && file.isHere && file.isUploaded
                && !busy.contains(file.path) {
                try? FileManager.default.evictUbiquitousItem(at: file.url)
            }
        }
        report(state: "ready")
    }

    private func report(state: String) {
        var values: [String: Any] = ["state": state]
        let books = files.values.filter { $0.path.hasPrefix("Books/") }.sorted { $0.path < $1.path }
        if !books.isEmpty {
            values["files"] = books.map { file -> [String: Any] in
                var value: [String: Any] = ["name": String(file.path.dropFirst(6)), "size": file.size]
                if file.isUploaded { value["uploaded"] = true }
                if let progress = file.progress { value["progress"] = (progress * 20).rounded() / 20 }
                return value
            }
        }
        // Every page turn on another device ends up here: only say what's new.
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: .sortedKeys),
              let status = String(data: data, encoding: .utf8), status != lastStatus else { return }
        lastStatus = status
        postScreenEvent("cloud", "status", values)
    }

    // MARK: States, both ways

    /// `<book>/<name>` of a file in Sync, if it's one of ours.
    private static func isState(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        return parts.count == 3 && parts[0] == "Sync" && (parts[2].hasSuffix(".json") || isCover(String(parts[2])))
    }

    private static func isCover(_ name: String) -> Bool {
        name == "cover.jpg" || name.hasPrefix("custom-") && name.hasSuffix(".jpg")
    }

    private func isOwn(_ path: String) -> Bool { path.hasSuffix("/\(device).json") }

    private func modified(_ url: URL) -> Date? {
        try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    }

    private func pullStates() {
        guard let mirror else { return }
        var changed: [String] = []
        for file in files.values where Self.isState(file.path) {
            let local = mirror.appendingPathComponent(file.path)
            let known = modified(local)
            if isOwn(file.path) || file.path.hasSuffix(".jpg"), known != nil { continue }
            if let known, abs(known.timeIntervalSince(file.modified)) < 1 { continue }
            guard file.isHere else {
                try? FileManager.default.startDownloadingUbiquitousItem(at: file.url)
                continue
            }
            // A state is a few kilobytes: anything huge isn't one.
            guard file.size < 16 * 1024 * 1024 else { continue }
            if replace(local, with: file.url, modified: file.modified) { changed.append(file.path) }
        }
        if !changed.isEmpty { postScreenEvent("cloud", "changed", ["paths": changed]) }
    }

    private func pushStates() {
        guard let mirror, let root else { return }
        let sync = mirror.appendingPathComponent("Sync")
        for book in (try? FileManager.default.contentsOfDirectory(atPath: sync.path)) ?? [] {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: sync.appendingPathComponent(book).path)) ?? []
            // Covers first: the state that names one is of no use without it.
            for name in names.filter(Self.isCover) + ["\(device).json"] {
                let path = "Sync/\(book)/\(name)"
                let local = mirror.appendingPathComponent(path)
                guard let time = modified(local) else { continue }
                if let there = files[path], Self.isCover(name) || there.modified >= time.addingTimeInterval(-1) { continue }
                if replace(root.appendingPathComponent(path), with: local, modified: time) {
                    files[path] = CloudFile(path: path, url: root.appendingPathComponent(path), modified: time,
                                            size: 0, isHere: true, isUploaded: false)
                }
            }
        }
    }

    /// Coordinated, so iCloud never sees or gives half a file.
    private func replace(_ target: URL, with source: URL, modified: Date) -> Bool {
        var done = false
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges,
                                       writingItemAt: target, options: .forReplacing, error: &error) { source, target in
            do {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try self.checkAccount()
                try Data(contentsOf: source).write(to: target, options: .atomic)
                try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: target.path)
                done = true
            } catch {
                NSLog("cloud: %@: %@", target.lastPathComponent, error.localizedDescription)
            }
        }
        return done
    }

    func pushSoon() {
        work.async { self.pushStates() }
    }

    // MARK: Books

    /// Copies a book to iCloud. `name` is a file name Lua has made sure is free.
    func upload(_ book: String, from source: URL, name: String, wifiOnly: Bool) {
        work.async {
            let path = "Books/\(name)"
            guard let root = self.root, Self.isPlainName(name), !self.busy.contains(path) else { return }
            let size = (try? source.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            if wifiOnly, self.isExpensive, size > 20 * 1024 * 1024 {
                postScreenEvent("cloud", "waiting", ["id": book])
                return
            }
            self.busy.insert(path)
            let target = root.appendingPathComponent(path)
            self.transfers.async {
                var failure: Error?
                var error: NSError?
                NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &error) { target in
                    do {
                        try self.checkAccount()
                        let files = FileManager.default
                        try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                        if !files.fileExists(atPath: target.path) { try files.copyItem(at: source, to: target) }
                    } catch { failure = error }
                }
                self.finish(book, path, event: "uploaded", ["name": name], error ?? failure)
            }
        }
    }

    /// Downloads a book from iCloud and copies it to the library.
    func download(_ book: String, name: String, to folder: URL) {
        work.async {
            let path = "Books/\(name)"
            guard let root = self.root, Self.isPlainName(name), !self.busy.contains(path) else { return }
            self.busy.insert(path)
            let formats = Set([(name as NSString).pathExtension.lowercased()])
            self.transfers.async {
                var failure: Error?
                var values: [String: Any] = [:]
                do {
                    try self.checkAccount()
                    // Reading it is what downloads it.
                    let copy = try copyBook(root.appendingPathComponent(path), into: folder, formats: formats)
                    values["path"] = copy.path
                } catch { failure = error }
                self.finish(book, path, event: "downloaded", values, failure)
            }
        }
    }

    private func finish(_ book: String, _ path: String, event: String, _ values: [String: Any], _ error: Error?) {
        work.async { self.busy.remove(path) }
        var values = values
        values["id"] = book
        if let error {
            values["error"] = error.localizedDescription
            values["during"] = event
        }
        postScreenEvent("cloud", error == nil ? event : "failed", values)
    }

    func remove(name: String) {
        work.async {
            guard let root = self.root, Self.isPlainName(name) else { return }
            var error: NSError?
            NSFileCoordinator().coordinate(writingItemAt: root.appendingPathComponent("Books/\(name)"),
                                           options: .forDeleting, error: &error) { url in
                do { try FileManager.default.removeItem(at: url) } catch {
                    NSLog("cloud: can't remove: %@", error.localizedDescription)
                }
            }
        }
    }

    /// Names come from other devices' files: they must not lead out of Books.
    private static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.hasPrefix(".")
    }
}

// MARK: - C entry points for Lua

@_cdecl("ko_ios_cloud_start")
public func ko_ios_cloud_start(_ mirror: UnsafePointer<CChar>, _ device: UnsafePointer<CChar>) {
    CloudStore.shared.start(mirror: URL(fileURLWithPath: String(cString: mirror), isDirectory: true),
                            device: String(cString: device))
}

@_cdecl("ko_ios_cloud_use_account")
public func ko_ios_cloud_use_account() {
    CloudStore.shared.useThisAccount()
}

/// This device's states in the mirror changed.
@_cdecl("ko_ios_cloud_push")
public func ko_ios_cloud_push() {
    CloudStore.shared.pushSoon()
}

@_cdecl("ko_ios_cloud_upload")
public func ko_ios_cloud_upload(_ book: UnsafePointer<CChar>, _ path: UnsafePointer<CChar>,
                                _ name: UnsafePointer<CChar>, _ wifiOnly: Bool) {
    CloudStore.shared.upload(String(cString: book), from: URL(fileURLWithPath: String(cString: path)),
                             name: String(cString: name), wifiOnly: wifiOnly)
}

@_cdecl("ko_ios_cloud_download")
public func ko_ios_cloud_download(_ book: UnsafePointer<CChar>, _ name: UnsafePointer<CChar>,
                                  _ folder: UnsafePointer<CChar>) {
    CloudStore.shared.download(String(cString: book), name: String(cString: name),
                               to: URL(fileURLWithPath: String(cString: folder), isDirectory: true))
}

@_cdecl("ko_ios_cloud_remove")
public func ko_ios_cloud_remove(_ name: UnsafePointer<CChar>) {
    CloudStore.shared.remove(name: String(cString: name))
}

/// "iPhone" or "iPad", or the device's own name where iOS gives it out.
@_cdecl("ko_ios_device_name")
public func ko_ios_device_name() -> UnsafePointer<CChar>? {
    // Never freed: asked for once.
    UnsafePointer(strdup(MainActor.assumeIsolated { UIDevice.current.name }))
}
