//
// BookAssistant.swift
//
// X-Ray and recaps by Apple's on-device model (see
// frontend/apps/reader/modules/readerassistant.lua, which finds the text). The
// cloud models in FoundationModels are deliberately not used: books stay here.
//

import CryptoKit
import FoundationModels
import SwiftUI

@_cdecl("ko_ios_assistant_available")
public func ko_ios_assistant_available() -> Bool {
    if #available(iOS 26.0, *) { return SystemLanguageModel.default.isAvailable }
    return false
}

private struct AssistantSnapshot: Decodable, Equatable {
    struct Passage: Decodable, Equatable {
        var before: String
        /// From the name on.
        var text: String
        /// The name's, in characters.
        var length: Int
        var page: Int
        var chapter: String?

        var whole: String { Self.flat(before) + " " + Self.flat(text) }

        /// A line or two around the name, with the name in bold.
        var excerpt: AttributedString {
            let words = Self.flat(before).split(separator: " ")
            let lead = words.suffix(8).joined(separator: " ")
            var name = AttributedString(Self.flat(String(text.prefix(length))))
            name.font = .callout.bold()
            return AttributedString((words.count > 8 ? "…" : "") + lead + (lead.isEmpty ? "" : " "))
                + name + AttributedString(Self.flat(String(text.dropFirst(length)), trimmed: false))
        }

        private static func flat(_ text: String, trimmed: Bool = true) -> String {
            let flat = text.replacing(#/\s+/#, with: " ")
            return trimmed ? flat.trimmingCharacters(in: .whitespaces) : flat
        }
    }

    struct Book: Decodable, Equatable {
        var title: String
        var file: String
    }

    var kind: String
    var title: String
    var language: String?
    var passages: [Passage]?
    var total: Int?
    var books: [Book]?
}

@MainActor
@Observable
private final class AssistantModel {
    var snapshot: AssistantSnapshot?
}

@MainActor
final class AssistantScreen: NativeScreen {
    static let shared = AssistantScreen()
    let name = "assistant"
    private let model = AssistantModel()
    var style: NativeScreenStyle { .sheet(detents: [.medium(), .large()], undimmed: false) }

    func apply(_ data: Data) throws {
        let snapshot = try JSONDecoder().decode(AssistantSnapshot.self, from: data)
        // The same again, as when night mode changes, mustn't start over.
        if model.snapshot != snapshot { model.snapshot = snapshot }
    }

    func makeView() -> AnyView {
        if #available(iOS 26.0, *) { return AnyView(AssistantView(model: model)) }
        return AnyView(EmptyView())
    }
}

// MARK: - The model

private enum AssistantError: Error { case language, nothing }

@available(iOS 26.0, *)
private struct Assistant {
    // Works on text the reader already has, rather than writing anything new.
    let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
    let language: String?

    /// Room for text in one request, in characters. English runs to about four
    /// a token; other languages to fewer.
    var room: Int { max(model.contextSize - 1400, 1200) * 3 }

    /// Given more at once, it writes about one scene and leaves out the rest.
    var partSize: Int { min(room, 9000) }

    func check() throws {
        if let language, !language.isEmpty, !model.supportsLocale(Locale(identifier: language)) {
            throw AssistantError.language
        }
    }

    func ask(_ instructions: String, _ prompt: String, length: Int) async throws -> String {
        let session = LanguageModelSession(model: model, instructions: instructions)
        let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: length)
        return try await session.respond(to: prompt, options: options).content
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: X-Ray

    // Not "most recently": it can't be relied on to tell what came last.
    static let xrayInstructions = """
        You help a reader who has forgotten a name in the book they are reading. Say who or what it is in two \
        or three plain sentences: their role, whom they are close to or against, and the main things they have \
        done. Use only the passages, which come from the part already read. The reader has not read further. If \
        you know this book from elsewhere, do not use that: it would spoil it. Do not mention the passages, do \
        not say when things happened, and do not guess at what is left out.
        """

    func explain(_ name: String, _ passages: [String]) async throws -> String {
        var chosen = passages
        while true {
            // Too many: leave out every other one, but never the first or last.
            while chosen.count > 2, chosen.reduce(0, { $0 + $1.count + 8 }) > room { chosen = Self.thin(chosen) }
            let list = chosen.joined(separator: "\n\n")
            do {
                return try await ask(Self.xrayInstructions, "Name: \(name)\n\nPassages:\n\(list)", length: 220)
            } catch where chosen.count > 2 && !(error is CancellationError) {
                chosen = Self.thin(chosen)
            }
        }
    }

    private static func thin(_ items: [String]) -> [String] {
        let last = items.count - 1
        return items.indices.filter { index in
            index == 0 || index == last || (last > 2 && index.isMultiple(of: 2))
        }.map { items[$0] }
    }

    // MARK: Recaps

    static let partInstructions = """
        Summarize this part of a book in at most 90 words. Cover all of it, from its beginning to its end: say what \
        happens, in order, with the names of the people and places. Use only what the text says. Write plain sentences in the past tense, with no heading.
        """

    static let wholeInstructions = """
        These are notes on a book, in order. Write a recap of at most 220 words for someone picking the book up \
        again: who the main people are, what has happened, and how things stand at the end of the notes. Use only \
        the notes. If you know this book from elsewhere, do not use that: it would spoil it. Write two to four \
        short paragraphs of plain sentences, with no heading.
        """

    /// Summarizes a book in parts, then the parts together. Returns nil for the
    /// text if none of it could be summarized, and how many parts were left out.
    func recap(_ text: String, progress: @MainActor (Int, Int) -> Void) async throws -> (String?, Int) {
        let parts = Self.split(text, partSize)
        var notes: [String] = [], missed = 0
        for (index, part) in parts.enumerated() {
            await progress(index + 1, parts.count)
            try Task.checkCancellation()
            // The last part grows as the reader goes on, so there's no use in keeping it.
            if let note = try await summarize(part, keep: index < parts.count - 1) { notes.append(note) } else { missed += 1 }
        }
        guard !notes.isEmpty else { return (nil, missed) }
        await progress(parts.count, parts.count)
        // A long book's notes can be too much for one request themselves.
        while notes.count > 1, notes.reduce(0, { $0 + $1.count + 2 }) > room {
            var shorter: [String] = []
            for group in Self.split(notes.joined(separator: "\n"), room) {
                try Task.checkCancellation()
                if let note = try await summarize(group, keep: true) { shorter.append(note) }
            }
            guard !shorter.isEmpty, shorter.count < notes.count else { break }
            notes = shorter
        }
        let joined = notes.joined(separator: "\n\n")
        return (try await kept("whole" + joined, keep: true) {
            try await ask(Self.wholeInstructions, String(joined.prefix(room)), length: 450)
        }, missed)
    }

    /// A part it can't do in one go is tried in halves; what still fails is left out.
    private func summarize(_ part: String, keep: Bool, depth: Int = 0) async throws -> String? {
        do {
            return try await kept(part, keep: keep) { try await ask(Self.partInstructions, part, length: 200) }
        } catch {
            try Task.checkCancellation()
            guard depth < 2, part.count > 1500 else {
                NSLog("BookAssistant: left out a part: %@", String(describing: error))
                return nil
            }
            var notes: [String] = []
            for half in Self.split(part, part.count / 2 + 1) {
                if let note = try await summarize(half, keep: keep, depth: depth + 1) { notes.append(note) }
            }
            return notes.isEmpty ? nil : notes.joined(separator: " ")
        }
    }

    /// Cuts between paragraphs, always at the same places from the start, so
    /// that parts done before are found again further on in the book.
    static func split(_ text: String, _ size: Int) -> [String] {
        var parts: [String] = [], part = "", count = 0
        func finish() {
            if !part.isEmpty { parts.append(part) }
            part = ""
            count = 0
        }
        for line in text.split(whereSeparator: \.isNewline) {
            var rest = line[...]
            while !rest.isEmpty {
                let piece = rest.prefix(size)
                rest = rest.dropFirst(size)
                if count + piece.count + 1 > size { finish() }
                part += (part.isEmpty ? "" : "\n") + piece
                count += piece.count + 1
            }
        }
        finish()
        return parts
    }

    private static let folder = URL.cachesDirectory.appending(path: "Recaps", directoryHint: .isDirectory)

    /// Keeps what the model wrote, by what it was given. Raise the number when the instructions change.
    private func kept(_ input: String, keep: Bool, _ work: () async throws -> String) async throws -> String {
        let hash = SHA256.hash(data: Data("2\n\(input)".utf8)).map { String(format: "%02x", $0) }.joined()
        let file = Self.folder.appending(path: hash + ".txt")
        if let saved = try? String(contentsOf: file, encoding: .utf8) { return saved }
        let text = try await work()
        guard !text.isEmpty else { throw AssistantError.nothing }
        if keep {
            try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: file, options: .atomic)
        }
        return text
    }
}

// MARK: - Views

@available(iOS 26.0, *)
private struct AssistantView: View {
    let model: AssistantModel

    var body: some View {
        NavigationStack {
            Group {
                if let snapshot = model.snapshot {
                    if snapshot.kind == "xray" { XRayView(snapshot: snapshot) } else { RecapView(snapshot: snapshot) }
                }
            }
            .navigationTitle(model.snapshot?.title ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { NativeScreens.host("assistant")?.dismissByUser() }
                }
            }
        }
    }
}

private enum Answer: Equatable {
    case working(String)
    case text(String, missed: Int)
    case failed(String)

    static func failure(_ error: Error) -> Answer {
        if case AssistantError.language = error { return .failed("The on-device model doesn’t support this book’s language.") }
        return .failed("The on-device model couldn’t answer for this text.")
    }
}

private struct AnswerView: View {
    let answer: Answer

    var body: some View {
        switch answer {
        case .working(let what):
            HStack(spacing: 12) {
                ProgressView()
                Text(what).foregroundStyle(.secondary).monospacedDigit()
            }
        case .text(let text, _): Text(text).textSelection(.enabled)
        case .failed(let why): Text(why).foregroundStyle(.secondary)
        }
    }
}

@available(iOS 26.0, *)
private struct XRayView: View {
    let snapshot: AssistantSnapshot
    @State private var answer = Answer.working("Reading the passages")

    private var passages: [AssistantSnapshot.Passage] { snapshot.passages ?? [] }

    var body: some View {
        List {
            Section {
                AnswerView(answer: answer)
            } footer: {
                Text("Written on this device by AI, from what you’ve read so far. It can be wrong.")
            }
            Section(heading) {
                ForEach(passages.indices, id: \.self) { index in
                    Button { postScreenEvent("assistant", "goto", ["index": index + 1]) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(passages[index].excerpt).font(.callout).lineLimit(4)
                            Text(place(passages[index])).font(.caption).foregroundStyle(.secondary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .task(id: snapshot) {
            answer = .working("Reading the passages")
            do {
                let assistant = Assistant(language: snapshot.language)
                try assistant.check()
                let text = try await assistant.explain(snapshot.title, passages.map(\.whole))
                answer = .text(text, missed: 0)
            } catch {
                if !Task.isCancelled { answer = .failure(error) }
            }
        }
    }

    private var heading: String {
        let total = snapshot.total ?? passages.count
        return total > passages.count ? "\(passages.count) of \(total) mentions so far"
            : total == 1 ? "1 mention so far" : "\(total) mentions so far"
    }

    private func place(_ passage: AssistantSnapshot.Passage) -> String {
        guard let chapter = passage.chapter, !chapter.isEmpty else { return "Page \(passage.page)" }
        return "Page \(passage.page), \(chapter)"
    }
}

@available(iOS 26.0, *)
private struct RecapView: View {
    let snapshot: AssistantSnapshot
    @State private var answers: [Int: Answer] = [:]

    private var books: [AssistantSnapshot.Book] { snapshot.books ?? [] }

    var body: some View {
        List {
            ForEach(books.indices, id: \.self) { index in
                Section(books[index].title) {
                    AnswerView(answer: answers[index] ?? .working("Waiting"))
                    if case .text(_, let missed) = answers[index], missed > 0 {
                        Text(missed == 1 ? "One part of the book couldn’t be read." : "\(missed) parts of the book couldn’t be read.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            Section {} footer: {
                Text("Written on this device by AI. It can be wrong. A long book takes a few minutes the first time.")
            }
        }
        .task(id: snapshot) {
            answers = [:]
            for (index, book) in books.enumerated() {
                answers[index] = .working("Reading")
                do {
                    let assistant = Assistant(language: snapshot.language)
                    try assistant.check()
                    let text = try String(contentsOfFile: book.file, encoding: .utf8)
                    let (recap, missed) = try await assistant.recap(text) { part, count in
                        answers[index] = .working(count > 1 ? "Reading part \(part) of \(count)" : "Reading")
                    }
                    answers[index] = recap.map { .text($0, missed: missed) } ?? .failure(AssistantError.nothing)
                } catch {
                    if Task.isCancelled { return }
                    answers[index] = .failure(error)
                }
            }
        }
    }
}
