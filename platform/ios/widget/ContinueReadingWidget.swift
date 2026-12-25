//
// ContinueReadingWidget.swift
//
// The book being read, on the Home Screen and the Lock Screen.
//

import SwiftUI
import WidgetKit

struct ReadingEntry: TimelineEntry {
    let date: Date
    let shelf: WidgetShelf
    var covers: [String: UIImage] = [:]
    var book: WidgetShelf.Book? { shelf.books.first }
}

struct ReadingProvider: TimelineProvider {
    func placeholder(in context: Context) -> ReadingEntry { .init(date: .now, shelf: .sample) }

    func getSnapshot(in context: Context, completion: @escaping (ReadingEntry) -> Void) {
        let entry = entry()
        completion(context.isPreview && entry.book == nil ? .init(date: .now, shelf: .sample) : entry)
    }

    /// The app asks for a new one when something changes. By itself only the day does.
    func getTimeline(in context: Context, completion: @escaping (Timeline<ReadingEntry>) -> Void) {
        let now = entry()
        let midnight = Calendar.current.nextDate(after: now.date, matching: DateComponents(hour: 0, minute: 0),
                                                 matchingPolicy: .nextTime)
        let next = midnight.map { ReadingEntry(date: $0, shelf: now.shelf, covers: now.covers) }
        completion(Timeline(entries: [now] + (next.map { [$0] } ?? []), policy: .never))
    }

    private func entry() -> ReadingEntry {
        let folder = WidgetShelf.folder
        let shelf = WidgetShelf.load(from: folder)
        var covers: [String: UIImage] = [:]
        for book in shelf.books {
            covers[book.id] = folder.flatMap { UIImage(contentsOfFile: $0.appending(path: book.coverName).path) }
        }
        return ReadingEntry(date: .now, shelf: shelf, covers: covers)
    }
}

extension WidgetShelf {
    static let sample = WidgetShelf(books: [Book(id: "1", title: "Your Book", author: "Its Author", percent: 0.42)],
                                    seconds: 720, goal: 20, day: dayName(.now))
}

struct ReadingWidgetView: View {
    let entry: ReadingEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryCircular: ReadingRing(book: entry.book)
        case .accessoryRectangular: ReadingLines(book: entry.book)
        case .accessoryInline: ReadingInline(book: entry.book)
        case .systemMedium: MediumReading(entry: entry)
        default: SmallReading(entry: entry)
        }
    }
}

// MARK: - Home Screen

struct SmallReading: View {
    let entry: ReadingEntry

    var body: some View {
        if let book = entry.book {
            VStack(alignment: .leading, spacing: 6) {
                WidgetCover(book: book, image: entry.covers[book.id])
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                Text(book.title).font(.caption.weight(.semibold)).lineLimit(1).privacySensitive()
                ReadingProgress(book: book)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Continue \(book.title)")
            .accessibilityValue(book.percentText)
        } else {
            NothingOpen()
        }
    }
}

struct MediumReading: View {
    let entry: ReadingEntry

    var body: some View {
        if let book = entry.book {
            HStack(spacing: 14) {
                WidgetCover(book: book, image: entry.covers[book.id])
                VStack(alignment: .leading, spacing: 4) {
                    Text(book.title).font(.subheadline.weight(.semibold)).lineLimit(2).privacySensitive()
                    if let author = book.author {
                        Text(author).font(.caption).foregroundStyle(.secondary).lineLimit(1).privacySensitive()
                    }
                    ReadingProgress(book: book)
                    Spacer(minLength: 2)
                    HStack(alignment: .bottom, spacing: 8) {
                        Today(shelf: entry.shelf, date: entry.date)
                        Spacer(minLength: 0)
                        ForEach(entry.shelf.books.dropFirst()) { other in
                            if let link = other.link {
                                Link(destination: link) {
                                    WidgetCover(book: other, image: entry.covers[other.id]).frame(width: 30, height: 45)
                                }
                                .accessibilityLabel("Open \(other.title)")
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        } else {
            NothingOpen()
        }
    }
}

private struct Today: View {
    let shelf: WidgetShelf
    let date: Date

    var body: some View {
        let minutes = shelf.minutes(on: date)
        HStack(spacing: 6) {
            ZStack {
                Circle().stroke(.tint.opacity(0.2), lineWidth: 4)
                Circle().trim(from: 0, to: shelf.goalPart(on: date))
                    .stroke(.tint, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 24, height: 24)
            .widgetAccentable()
            VStack(alignment: .leading, spacing: 0) {
                Text("\(minutes) min").font(.caption.weight(.semibold)).monospacedDigit()
                Text("of \(shelf.goal)").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Read today")
        .accessibilityValue("\(minutes) of \(shelf.goal) minutes")
    }
}

struct WidgetCover: View {
    let book: WidgetShelf.Book
    let image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().widgetAccentedRenderingMode(.desaturated).scaledToFit()
            } else {
                Text(book.title)
                    .font(.system(size: 9, weight: .semibold, design: .serif))
                    .minimumScaleFactor(0.6)
                    .foregroundStyle(.white)
                    .padding(4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(Color(red: 0.28, green: 0.36, blue: 0.42))
                    .aspectRatio(2 / 3, contentMode: .fit)
            }
        }
        .clipShape(.rect(cornerRadius: 4))
        .privacySensitive()
        .accessibilityHidden(true)
    }
}

private struct ReadingProgress: View {
    let book: WidgetShelf.Book

    var body: some View {
        HStack(spacing: 6) {
            ProgressView(value: book.percent).widgetAccentable()
            Text(book.percent, format: .percent.precision(.fractionLength(0)))
                .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

private struct NothingOpen: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "book.closed").font(.title2).foregroundStyle(.tint)
            Spacer(minLength: 0)
            Text("Nothing open").font(.headline)
            Text("Open a book and it shows up here.").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - Lock Screen

struct ReadingRing: View {
    let book: WidgetShelf.Book?

    var body: some View {
        Gauge(value: book?.percent ?? 0) {
            Image(systemName: "book.fill")
        } currentValueLabel: {
            if let book { Text(book.percentText) } else { Image(systemName: "book.closed") }
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .accessibilityLabel("Reading progress")
        .accessibilityValue(book?.percentText ?? "Nothing open")
    }
}

struct ReadingLines: View {
    let book: WidgetShelf.Book?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let book {
                Text(book.title).font(.headline).lineLimit(1).privacySensitive().widgetAccentable()
                if let author = book.author { Text(author).font(.caption).lineLimit(1).privacySensitive() }
                ProgressView(value: book.percent)
            } else {
                Text("Nothing open").font(.headline)
                Text("Open a book to see it here.").font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ReadingInline: View {
    let book: WidgetShelf.Book?

    var body: some View {
        if let book {
            Label("\(book.percentText) · \(book.title)", systemImage: "book").privacySensitive()
        } else {
            Label("Nothing open", systemImage: "book")
        }
    }
}

private extension WidgetShelf.Book {
    var percentText: String { percent.formatted(.percent.precision(.fractionLength(0))) }
}
