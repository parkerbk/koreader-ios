//
// BookStatusSheet.swift
//
// The end of a book, and "Book status" while reading it: rating, review, time
// spent and what to read next (see
// frontend/apps/reader/modules/readernativestatus.lua).
//

import SwiftUI

private struct BookStatusSnapshot: Decodable {
    struct Next: Decodable {
        var path: String
        var title: String
        var author: String?
        var cover: String?
        var reason: String
    }

    var at_end: Bool
    var title: String
    var author: String?
    var cover: String?
    var status: String
    var rating: Int
    var review: String?
    var seconds: Double?
    var days: Int?
    var since: Double?
    var highlights: Int?
    var notes: Int?
    var up_next: Next?
}

@MainActor
@Observable
private final class BookStatusModel {
    var snapshot: BookStatusSnapshot?
}

@MainActor
final class BookStatusScreen: NativeScreen {
    static let shared = BookStatusScreen()
    let name = "status"
    private let model = BookStatusModel()
    var style: NativeScreenStyle { .sheet(detents: [.large()], undimmed: false) }

    func apply(_ data: Data) throws {
        model.snapshot = try JSONDecoder().decode(BookStatusSnapshot.self, from: data)
    }

    func makeView() -> AnyView { AnyView(BookStatusView(model: model)) }
}

private func send(_ event: String, _ values: [String: Any] = [:]) {
    postScreenEvent("status", event, values)
}

private struct BookStatusView: View {
    let model: BookStatusModel

    var body: some View {
        NavigationStack {
            Group {
                if let book = model.snapshot { form(book) }
            }
            .navigationTitle(model.snapshot?.at_end == true ? "End of Book" : "Book Status")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { NativeScreens.host("status")?.dismissByUser() }
                }
            }
        }
    }

    private func form(_ book: BookStatusSnapshot) -> some View {
        Form {
            Section { header(book) }
            if let next = book.up_next {
                Section(next.heading) { UpNextRow(next: next) }
            }
            if book.seconds != nil || book.highlights != nil {
                Section("Your Reading") { facts(book) }
            }
            ReviewSection(review: book.review ?? "")
            Section {
                Button("Go to Beginning", systemImage: "arrow.uturn.backward") { send("beginning") }
                Button("Library", systemImage: "books.vertical") { send("library") }
            }
            if book.at_end {
                Section {
                    // KOReader asks before it deletes anything.
                    Button("Delete Book…", systemImage: "trash", role: .destructive) { send("delete") }
                        .foregroundStyle(.red)
                }
            }
        }
    }

    private func header(_ book: BookStatusSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 18) {
                CoverImage(path: book.cover, title: book.title, author: book.author, width: 84)
                VStack(alignment: .leading, spacing: 4) {
                    Text(book.title).font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                    if let author = book.author { Text(author).font(.subheadline).foregroundStyle(.secondary) }
                    RatingView(rating: book.rating) { send("set_rating", ["rating": $0]) }
                        .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if book.at_end, book.status != "complete" {
                Button { send("set_status", ["status": "complete"]) } label: {
                    Text("Mark as Finished").font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
            } else {
                Picker("Status", selection: Binding { book.status } set: { send("set_status", ["status": $0]) }) {
                    Text("Reading").tag("reading")
                    Text("On Hold").tag("abandoned")
                    Text("Finished").tag("complete")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func facts(_ book: BookStatusSnapshot) -> some View {
        if let seconds = book.seconds {
            LabeledContent("Time read", value: readingTime(seconds))
            if let days = book.days { LabeledContent("Read on", value: dayCount(days)) }
            if let since = book.since {
                LabeledContent("Started", value: Date(timeIntervalSince1970: since).formatted(date: .abbreviated, time: .omitted))
            }
        }
        if let highlights = book.highlights {
            LabeledContent("Highlights", value: highlights.formatted())
            if let notes = book.notes { LabeledContent("Notes", value: notes.formatted()) }
            Button("Share Highlights", systemImage: "square.and.arrow.up") { send("share") }
        }
    }
}

private extension BookStatusSnapshot.Next {
    var heading: String {
        switch reason {
        case "series": "Next in the Series"
        case "started": "Continue Reading"
        default: "Up Next"
        }
    }
}

private struct UpNextRow: View {
    let next: BookStatusSnapshot.Next

    var body: some View {
        Button { send("open_next") } label: {
            HStack(spacing: 14) {
                CoverImage(path: next.cover, title: next.title, width: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(next.title).font(.headline).lineLimit(2)
                    if let author = next.author {
                        Text(author).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Text("Read").font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

/// Keeps the text here while it's being typed: snapshots come back later.
private struct ReviewSection: View {
    let review: String
    @State private var text: String

    init(review: String) {
        self.review = review
        _text = State(initialValue: review)
    }

    var body: some View {
        Section("Your Review") {
            TextField("What did you think of it?", text: $text, axis: .vertical)
                .lineLimit(3...10)
                .onChange(of: text) { _, text in
                    if text != review { send("set_review", ["text": text]) }
                }
        }
    }
}
