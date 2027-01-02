import SwiftUI
import WidgetKit

// The complication: the app's icon, and a tap opens HQ on the bots list. The picture follows the icon the iPhone
// wears: the watch app keeps the name the iPhone sent (`WatchIconStore`) and asks WidgetKit to draw again when it changes.

private struct OpenHQEntry: TimelineEntry {
    let date: Date
    /// `WatchHandoff.icon`; nil until the iPhone has said (the app's own icon).
    let icon: String?
}

private struct OpenHQProvider: TimelineProvider {
    func placeholder(in context: Context) -> OpenHQEntry { .init(date: .now, icon: nil) }
    func getSnapshot(in context: Context, completion: @escaping (OpenHQEntry) -> Void) {
        completion(.init(date: .now, icon: context.isPreview ? nil : WatchIconStore().current()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<OpenHQEntry>) -> Void) {
        completion(Timeline(entries: [.init(date: .now, icon: WatchIconStore().current())], policy: .never))
    }
}

private struct OpenHQView: View {
    let entry: OpenHQEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var rendering

    var body: some View {
        OpenHQFace(family: family, icon: entry.icon, rendering: rendering)
            .widgetURL(URL(string: "hermeshq-watch://bots"))
            .containerBackground(.fill.tertiary, for: .widget)
    }
}

@main struct HermesWatchComplication: Widget {
    let kind = "HermesWatchOpen"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: OpenHQProvider()) { entry in OpenHQView(entry: entry) }
            .configurationDisplayName("HQ")
            .description("Opens your bots.")
            .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
    }
}
