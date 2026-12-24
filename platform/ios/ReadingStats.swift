//
// ReadingStats.swift
//
// Reading goal, streak and time read (see frontend/ui/readingstats.lua).
//

import Charts
import SwiftUI

private struct StatsSnapshot: Decodable {
    struct Day: Decodable {
        var day: String
        var seconds: Double
    }
    struct Book: Decodable, Hashable {
        var title: String
        var author: String?
        var cover: String?
        var seconds: Double
    }
    struct Finished: Decodable, Identifiable {
        var path: String
        var title: String
        var cover: String?
        var id: String { path }
    }
    /// Minutes a day.
    var goal: Int
    /// Days are written 2026-12-24.
    var today: String
    var streak: Int
    var best_streak: Int
    var days: [Day]?
    var seconds: Double
    var pages: Int
    var books: [Book]?
    var finished: [Finished]?
    var has_more: Bool?
}

/// "45 min", "2 hr 5 min", "1,204 hr", as KOReader's bars write it.
func readingTime(_ seconds: Double) -> String {
    let minutes = Int((seconds / 60).rounded(.down))
    let units: Set<Duration.UnitsFormatStyle.Unit> = minutes >= 6000 ? [.hours] : [.hours, .minutes]
    return Duration.seconds(minutes * 60).formatted(.units(allowed: units, width: .abbreviated))
        .replacingOccurrences(of: ",", with: minutes >= 6000 ? "," : "")
}

@MainActor
@Observable
private final class StatsModel {
    var snapshot: StatsSnapshot?
}

@MainActor
final class StatsScreen: NativeScreen {
    static let shared = StatsScreen()
    let name = "stats"
    private let model = StatsModel()
    var style: NativeScreenStyle { .sheet(detents: [.large()], undimmed: false) }

    func apply(_ data: Data) throws {
        model.snapshot = try JSONDecoder().decode(StatsSnapshot.self, from: data)
    }

    func makeView() -> AnyView { AnyView(StatsView(model: model)) }
}

/// Today against the goal, as a ring.
struct GoalRing: View {
    let seconds: Double
    let goal: Int
    var width: CGFloat = 5

    private var part: Double { min(seconds / Double(max(goal, 1) * 60), 1) }

    var body: some View {
        ZStack {
            Circle().stroke(.tint.opacity(0.2), lineWidth: width)
            Circle().trim(from: 0, to: part)
                .stroke(.tint, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(width / 2)
        .accessibilityHidden(true)
    }
}

private struct StatsView: View {
    let model: StatsModel

    var body: some View {
        NavigationStack {
            Group {
                if let snapshot = model.snapshot { form(snapshot) }
            }
            .navigationTitle("Reading Stats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { NativeScreens.host("stats")?.dismissByUser() }
                }
            }
        }
    }

    private func form(_ snapshot: StatsSnapshot) -> some View {
        Form {
            TodaySection(snapshot: snapshot)
            if let days = snapshot.days {
                TimeSection(days: days, today: snapshot.today, goal: snapshot.goal)
            }
            Section(String(snapshot.today.prefix(4))) {
                LabeledContent("Books finished", value: (snapshot.finished?.count ?? 0).formatted())
                if let finished = snapshot.finished {
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .bottom, spacing: 12) {
                            ForEach(finished) { CoverImage(path: $0.cover, title: $0.title, width: 60) }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
            }
            if let books = snapshot.books {
                Section("Most Read in the Last Year") {
                    ForEach(books, id: \.self) { book in
                        HStack(spacing: 12) {
                            CoverImage(path: book.cover, title: book.title, width: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(book.title).lineLimit(2)
                                if let author = book.author {
                                    Text(author).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 8)
                            Text(readingTime(book.seconds)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            if snapshot.days != nil {
                Section("All Time") {
                    LabeledContent("Time read", value: readingTime(snapshot.seconds))
                    LabeledContent("Pages read", value: snapshot.pages.formatted())
                    LabeledContent("Longest streak", value: dayCount(snapshot.best_streak))
                    if snapshot.has_more == true {
                        Button("Reading Calendar") { postScreenEvent("stats", "more") }
                    }
                }
            }
        }
    }
}

func dayCount(_ days: Int) -> String {
    days == 1 ? "1 day" : "\(days.formatted()) days"
}

private struct TodaySection: View {
    let snapshot: StatsSnapshot

    private var seconds: Double { snapshot.days?.first { $0.day == snapshot.today }?.seconds ?? 0 }
    private var goal: Binding<Int> {
        Binding { snapshot.goal } set: { postScreenEvent("stats", "set_goal", ["minutes": $0]) }
    }

    var body: some View {
        Section {
            HStack(spacing: 20) {
                GoalRing(seconds: seconds, goal: snapshot.goal, width: 10).frame(width: 84, height: 84)
                VStack(alignment: .leading, spacing: 4) {
                    Text(readingTime(seconds)).font(.title.bold()).monospacedDigit()
                    Text(seconds >= Double(snapshot.goal * 60) ? "Today’s goal reached" : "of \(snapshot.goal) min today")
                        .foregroundStyle(.secondary)
                    if snapshot.streak > 0 {
                        HStack(spacing: 6) {
                            Image(systemName: "flame").foregroundStyle(.tint).accessibilityHidden(true)
                            Text("\(dayCount(snapshot.streak)) in a row")
                        }
                        .font(.subheadline)
                    }
                }
            }
            .padding(.vertical, 6)
            .accessibilityElement(children: .combine)
            Stepper("Daily goal: \(snapshot.goal) min", value: goal, in: 5...600, step: 5)
        } footer: {
            if snapshot.days == nil { Text("Your reading time shows here once you’ve read for a few minutes.") }
        }
    }
}

private struct TimeSection: View {
    enum Span: String, CaseIterable { case week = "Week", month = "Month", year = "Year" }

    struct Bar: Identifiable {
        var start: Date
        var minutes: Double
        var id: Date { start }
    }

    let days: [StatsSnapshot.Day]
    let today: String
    let goal: Int
    @State private var span = Span.week
    @State private var selected: Date?

    private static let calendar = Calendar(identifier: .gregorian)

    private static func date(_ day: String) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// A bar for every day (or month), with none left out where nothing was read.
    private var bars: [Bar] {
        let calendar = Self.calendar
        guard let end = Self.date(today) else { return [] }
        let unit: Calendar.Component = span == .year ? .month : .day
        let count = switch span { case .week: 7; case .month: 30; case .year: 12 }
        let last = calendar.dateInterval(of: unit, for: end)?.start ?? end
        var minutes: [Date: Double] = [:]
        for day in days {
            guard let date = Self.date(day.day), let start = calendar.dateInterval(of: unit, for: date)?.start else { continue }
            minutes[start, default: 0] += day.seconds / 60
        }
        return (0..<count).reversed().compactMap { back in
            calendar.date(byAdding: unit, value: -back, to: last).map { Bar(start: $0, minutes: minutes[$0] ?? 0) }
        }
    }

    var body: some View {
        let bars = bars
        let unit: Calendar.Component = span == .year ? .month : .day
        let chosen = selected.flatMap { date in bars.last { $0.start <= date } }
        // Round numbers on the axis, whichever unit it's in.
        let inHours = (bars.map(\.minutes).max() ?? 0) > 90
        let scale = inHours ? 60.0 : 1
        Section("Time Read") {
            Picker("Period", selection: $span) {
                ForEach(Span.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline(bars, chosen)).font(.title2.bold()).monospacedDigit()
                    Text(caption(chosen)).font(.subheadline).foregroundStyle(.secondary)
                }
                Chart(bars) { bar in
                    BarMark(x: .value("Date", bar.start, unit: unit), y: .value(inHours ? "Hours" : "Minutes", bar.minutes / scale), width: .ratio(0.65))
                        .clipShape(.rect(topLeadingRadius: 3, topTrailingRadius: 3))
                        .opacity(chosen == nil || chosen?.id == bar.id ? 1 : 0.35)
                    if span != .year, bar.id == bars.last?.id {
                        RuleMark(y: .value("Goal", Double(goal) / scale))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                            .foregroundStyle(Color.secondary)
                            .accessibilityLabel("Goal")
                    }
                }
                .foregroundStyle(.tint)
                .chartXSelection(value: $selected)
                .chartXAxis {
                    AxisMarks(values: .stride(by: unit, count: span == .month ? 7 : 1)) { _ in
                        AxisValueLabel(format: label, centered: true)
                    }
                }
                .chartYAxis {
                    AxisMarks(values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let amount = value.as(Double.self) { Text("\(amount.formatted()) \(inHours ? "hr" : "min")") }
                        }
                    }
                }
                .frame(height: 180)
            }
            .padding(.vertical, 6)
        }
        .onChange(of: span) { selected = nil }
    }

    private var label: Date.FormatStyle {
        switch span {
        case .week: .dateTime.weekday(.abbreviated)
        case .month: .dateTime.month(.abbreviated).day()
        case .year: .dateTime.month(.narrow)
        }
    }

    private func headline(_ bars: [Bar], _ chosen: Bar?) -> String {
        if let chosen { return readingTime(chosen.minutes * 60) }
        let total = bars.reduce(0) { $0 + $1.minutes } * 60
        let days = switch span { case .week: 7.0; case .month: 30.0; case .year: 365.0 }
        return readingTime(total / days) + " a day"
    }

    private func caption(_ chosen: Bar?) -> String {
        if let chosen {
            return span == .year ? chosen.start.formatted(.dateTime.month(.wide).year())
                : chosen.start.formatted(.dateTime.weekday(.wide).month().day())
        }
        return switch span {
        case .week: "Average over the last 7 days"
        case .month: "Average over the last 30 days"
        case .year: "Average over the last year"
        }
    }
}
