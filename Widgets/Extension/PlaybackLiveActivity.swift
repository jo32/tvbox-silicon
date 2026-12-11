#if os(iOS)
import ActivityKit
import SwiftUI
import WidgetData
import WidgetKit

/// Text-only Live Activity for the current lyric or subtitle line.
struct PlaybackLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PlaybackActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(context.state.kind == "music" ? "♪" : "字")
                    Text(context.state.title)
                        .font(.headline)
                        .lineLimit(1)
                    Spacer()
                    if !context.state.subtitle.isEmpty {
                        Text(context.state.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                if !context.state.line.isEmpty {
                    Text(context.state.line)
                        .font(.body.weight(.semibold))
                        .lineLimit(2)
                }
                if !context.state.next.isEmpty {
                    Text(context.state.next)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding()
            .activityBackgroundTint(Color.black.opacity(0.65))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(context.state.kind == "music" ? "♪" : "字")
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if !context.state.subtitle.isEmpty {
                        Text(context.state.subtitle)
                            .font(.caption)
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.state.title)
                            .font(.headline)
                            .lineLimit(1)
                        if !context.state.line.isEmpty {
                            Text(context.state.line)
                                .font(.body.weight(.semibold))
                                .lineLimit(2)
                        }
                        if !context.state.next.isEmpty {
                            Text(context.state.next)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            } compactLeading: {
                Text(context.state.kind == "music" ? "♪" : "字")
            } compactTrailing: {
                Text(context.state.line)
                    .font(.caption)
                    .lineLimit(1)
                    .frame(maxWidth: 90)
            } minimal: {
                Text(context.state.kind == "music" ? "♪" : "字")
            }
        }
    }
}
#endif
