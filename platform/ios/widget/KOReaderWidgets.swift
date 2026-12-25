import SwiftUI
import WidgetKit

@main
struct KOReaderWidgets: WidgetBundle {
    var body: some Widget { ContinueReadingWidget() }
}

struct ContinueReadingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ContinueReading", provider: ReadingProvider()) { entry in
            ReadingWidgetView(entry: entry)
                .containerBackground(.background, for: .widget)
                .widgetURL(entry.book?.link ?? URL(string: "koreader://library"))
        }
        .configurationDisplayName("Continue Reading")
        .description("The book you're reading and how far you are.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}
