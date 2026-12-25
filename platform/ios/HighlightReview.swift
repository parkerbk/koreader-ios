//
// HighlightReview.swift
//
// Daily Highlights: a few highlights from all your books, a page each (see
// frontend/ui/highlightreviewscreen.lua).
//

import SwiftUI

private struct ReviewSnapshot: Decodable {
    struct Highlight: Decodable, Identifiable {
        var id: Int
        var text: String
        var note: String?
        var chapter: String?
        /// Written 2026-12-24.
        var day: String?
        var title: String
        var author: String?
        var cover: String?

        var date: String? {
            guard let day, let date = try? Date(day, strategy: .iso8601.year().month().day()) else { return nil }
            return date.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: .gmt))
        }

        var shared: String {
            "“\(text)”\n\n\([title, author].compactMap { $0 }.joined(separator: ", "))"
        }
    }

    var highlights: [Highlight]?
    var has_more: Bool
}

@MainActor
@Observable
private final class ReviewModel {
    var snapshot: ReviewSnapshot?
}

@MainActor
final class ReviewScreen: NativeScreen {
    static let shared = ReviewScreen()
    let name = "review"
    private let model = ReviewModel()
    var style: NativeScreenStyle { .sheet(detents: [.large()], undimmed: false) }

    func apply(_ data: Data) throws {
        model.snapshot = try JSONDecoder().decode(ReviewSnapshot.self, from: data)
    }

    func makeView() -> AnyView { AnyView(ReviewView(model: model)) }
}

private struct ReviewView: View {
    let model: ReviewModel
    /// The highlight on screen; the last page, which has none, is 0.
    @State private var page = 1

    var body: some View {
        NavigationStack {
            Group {
                if let snapshot = model.snapshot {
                    if let highlights = snapshot.highlights {
                        pages(highlights, hasMore: snapshot.has_more)
                    } else {
                        ContentUnavailableView("No Highlights Yet", systemImage: "highlighter",
                                               description: Text("Highlight something while you read, and it comes back here on another day."))
                    }
                }
            }
            .navigationTitle("Daily Highlights")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { NativeScreens.host("review")?.dismissByUser() }
                }
            }
        }
    }

    private func pages(_ highlights: [ReviewSnapshot.Highlight], hasMore: Bool) -> some View {
        TabView(selection: $page) {
            ForEach(highlights) { HighlightPage(highlight: $0).tag($0.id) }
            DonePage(count: highlights.count, hasMore: hasMore) {
                postScreenEvent("review", "more")
            }
            .tag(0)
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .safeAreaInset(edge: .bottom) {
            Text(page == 0 ? " " : "\(page) of \(highlights.count)")
                .font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                .padding(.bottom, 8)
                .accessibilityHidden(page == 0)
        }
        .onChange(of: highlights.count) { old, _ in
            if page == 0 { page = old + 1 }     // to the first of the new ones
        }
        .onChange(of: page, initial: true) {
            if page == highlights.last?.id || page == 0 { postScreenEvent("review", "done") }
        }
    }
}

private struct HighlightPage: View {
    let highlight: ReviewSnapshot.Highlight

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text(highlight.text)
                    .font(.system(.title3, design: .serif))
                    .lineSpacing(5)
                    .textSelection(.enabled)
                    .padding(.leading, 16)
                    .overlay(alignment: .leading) {
                        Capsule().fill(.tint).frame(width: 4).accessibilityHidden(true)
                    }
                if let note = highlight.note {
                    Label { Text(note) } icon: { Image(systemName: "note.text").foregroundStyle(.secondary) }
                        .accessibilityLabel("Your note: \(note)")
                }
                HStack(spacing: 14) {
                    CoverImage(path: highlight.cover, title: highlight.title, width: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(highlight.title).font(.headline)
                        if let author = highlight.author { Text(author).font(.subheadline).foregroundStyle(.secondary) }
                        if let place = [highlight.chapter, highlight.date].compactMap({ $0 }).nonEmpty {
                            Text(place.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                HStack(spacing: 12) {
                    Button("Open in Book", systemImage: "book") { postScreenEvent("review", "open", ["id": highlight.id]) }
                    ShareLink(item: highlight.shared)
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: 600, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }
}

private extension Array {
    var nonEmpty: Self? { isEmpty ? nil : self }
}

private struct DonePage: View {
    let count: Int
    let hasMore: Bool
    let more: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Done for Today", systemImage: "checkmark.circle")
        } description: {
            Text(count == 1 ? "You’ve gone over a highlight." : "You’ve gone over \(count) highlights.")
        } actions: {
            if hasMore { Button("Show More", action: more).buttonStyle(.bordered) }
        }
    }
}
