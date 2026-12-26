//
// BackgroundHTTP.swift
//
// HTTP requests that don't hold up the app, for
// frontend/device/sdl/iossubprocess.lua. Lua starts one, asks now and then
// whether it's done, and takes the answer. Bodies come back as files.
//

import Foundation
import os
import UIKit

private struct HTTPOrder: Decodable {
    let url: String
    let method: String
    let headers: [String: String]
    let timeout: Double // without any answer
    let redirects: Int // how many to follow
}

private struct HTTPAnswer: Encodable {
    var status: Int?
    var headers: [String: String]?
    var file: String?
    var error: String?
}

private final class BackgroundHTTP: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = BackgroundHTTP()

    private struct Running {
        let task: URLSessionDownloadTask
        var redirects: Int
        var answer = HTTPAnswer()
        var isDone = false
    }

    private let running = OSAllocatedUnfairLock(initialState: [Int: Running]())
    private lazy var session: URLSession = {
        // No cookies, cache or saved logins: requests carry what Lua gave them.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    /// 0 when iOS can't do this one.
    func start(_ order: HTTPOrder, body: Data?) -> Int {
        guard let url = URL(string: order.url, encodingInvalidCharacters: false),
              ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil else { return 0 }
        var request = URLRequest(url: url)
        request.httpMethod = order.method
        request.timeoutInterval = order.timeout
        request.httpBody = body
        for (name, value) in order.headers { request.setValue(value, forHTTPHeaderField: name) }
        let task = session.downloadTask(with: request)
        running.withLockUnchecked { $0[task.taskIdentifier] = Running(task: task, redirects: order.redirects) }
        task.resume()
        return task.taskIdentifier
    }

    /// Nil while it runs. An answer is given once.
    func take(_ id: Int) -> HTTPAnswer? {
        running.withLockUnchecked { running in
            guard let entry = running[id] else { return HTTPAnswer(error: "closed") }
            guard entry.isDone else { return nil }
            running[id] = nil
            return entry.answer
        }
    }

    func cancel(_ id: Int) {
        let entry = running.withLockUnchecked { $0.removeValue(forKey: id) }
        entry?.task.cancel()
        if let file = entry?.answer.file { try? FileManager.default.removeItem(atPath: file) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // As LuaSocket does: never from HTTPS to HTTP, which would show the headers.
        let isSafe = request.url?.scheme?.lowercased() == "https" || response.url?.scheme?.lowercased() == "http"
        let follow = isSafe && running.withLockUnchecked { running in
            guard let left = running[task.taskIdentifier]?.redirects, left > 0 else { return false }
            running[task.taskIdentifier]?.redirects = left - 1
            return true
        }
        var request = request
        // Passwords, keys and cookies are for the server they were meant for. Which
        // header has one is up to the plugin, so only harmless ones go along.
        let original = task.originalRequest
        if Self.isSameServer(original?.url, request.url) {
            // iOS takes this one out of every redirect.
            if let password = original?.value(forHTTPHeaderField: "Authorization") {
                request.setValue(password, forHTTPHeaderField: "Authorization")
            }
        } else {
            for name in (request.allHTTPHeaderFields ?? [:]).keys where !Self.harmlessHeaders.contains(name.lowercased()) {
                request.setValue(nil, forHTTPHeaderField: name)
            }
        }
        completionHandler(follow ? request : nil)
    }

    private static let harmlessHeaders: Set = ["user-agent", "accept", "accept-encoding", "accept-language", "range"]

    /// The same scheme, host and port, or the same host's step up to HTTPS.
    private static func isSameServer(_ from: URL?, _ to: URL?) -> Bool {
        guard let from, let to, let host = from.host()?.lowercased(), host == to.host()?.lowercased() else { return false }
        func place(_ url: URL) -> (String?, Int) {
            let scheme = url.scheme?.lowercased()
            return (scheme, url.port ?? (scheme == "https" ? 443 : 80))
        }
        return place(from) == place(to) || place(from) == ("http", 80) && place(to) == ("https", 443)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // Gone once this returns.
        let file = FileManager.default.temporaryDirectory.appending(path: "http-\(UUID().uuidString)")
        let moved = (try? FileManager.default.moveItem(at: location, to: file)) != nil
        let isWanted = running.withLockUnchecked { running in
            guard running[downloadTask.taskIdentifier] != nil else { return false }
            if moved { running[downloadTask.taskIdentifier]?.answer.file = file.path }
            return true
        }
        if !isWanted { try? FileManager.default.removeItem(at: file) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        running.withLockUnchecked { running in
            guard var entry = running[task.taskIdentifier] else { return }
            if let error {
                entry.answer.error = Self.describe(error)
            } else if let response = task.response as? HTTPURLResponse {
                entry.answer.status = response.statusCode
                entry.answer.headers = Self.headers(of: response)
            } else {
                entry.answer.error = "closed"
            }
            entry.isDone = true
            running[task.taskIdentifier] = entry
        }
    }

    private static func headers(of response: HTTPURLResponse) -> [String: String] {
        var headers: [String: String] = [:]
        for (name, value) in response.allHeaderFields {
            headers["\(name)".lowercased()] = "\(value)"
        }
        // iOS has already decompressed the body.
        if let encoding = headers["content-encoding"], encoding.lowercased() != "identity" {
            headers["content-encoding"] = nil
            headers["content-length"] = nil
        }
        return headers
    }

    /// In LuaSocket's words where it has some: callers compare them.
    private static func describe(_ error: Error) -> String {
        switch (error as? URLError)?.code {
        case .timedOut: "timeout"
        case .cannotConnectToHost: "connection refused"
        case .cannotFindHost, .dnsLookupFailed: "host or service not provided, or not known"
        case .networkConnectionLost, .cancelled: "closed"
        case .notConnectedToInternet: "Network is unreachable"
        // Plain HTTP to a server that isn't on the local network, or encryption too
        // old for iOS. LuaSocket takes both, and checks certificates too.
        case .appTransportSecurityRequiresSecureConnection, .secureConnectionFailed: "insecure"
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid: "certificate verify failed"
        default: error.localizedDescription
        }
    }
}

/// Starts the request described by `json`; `body` may be NULL. Returns its
/// number, or 0 when iOS can't do it.
@_cdecl("ko_ios_http_start")
public func ko_ios_http_start(_ json: UnsafePointer<CChar>, _ body: UnsafePointer<UInt8>?, _ size: Int) -> Int32 {
    guard let order = try? JSONDecoder().decode(HTTPOrder.self, from: Data(bytes: json, count: strlen(json))) else { return 0 }
    return Int32(BackgroundHTTP.shared.start(order, body: body.map { Data(bytes: $0, count: size) }))
}

// Kept until the next call. Only Lua's thread calls ko_ios_http_take.
nonisolated(unsafe) private var lastAnswer: UnsafeMutablePointer<CChar>?

/// The answer as JSON, or NULL while there's none. Valid until the next call.
@_cdecl("ko_ios_http_take")
public func ko_ios_http_take(_ id: Int32) -> UnsafePointer<CChar>? {
    guard let answer = BackgroundHTTP.shared.take(Int(id)) else { return nil }
    free(lastAnswer)
    let json = (try? JSONEncoder().encode(answer)) ?? Data(#"{"error":"closed"}"#.utf8)
    lastAnswer = strdup(String(decoding: json, as: UTF8.self))
    return UnsafePointer(lastAnswer)
}

/// Lets the main thread do its other work for a moment, while Lua waits for an
/// answer: native screens go on moving, and what's tapped is kept for later. The
/// two modes are those SDL runs when it looks for events.
@_cdecl("ko_ios_run_loop")
public func ko_ios_run_loop(_ seconds: Double) {
    CFRunLoopRunInMode(.defaultMode, seconds, true)
    CFRunLoopRunInMode(CFRunLoopMode(RunLoop.Mode.tracking.rawValue as CFString), 0.002, true)
}

@_cdecl("ko_ios_http_cancel")
public func ko_ios_http_cancel(_ id: Int32) {
    BackgroundHTTP.shared.cancel(Int(id))
}
