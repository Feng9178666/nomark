import ActivityKit
import WidgetKit
import SwiftUI

struct DownloadLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: context.state.state == "已保存到相册" ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(context.state.state == "已保存到相册" ? Color.green : Color.accentColor)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.attributes.title.isEmpty ? "去水印" : context.attributes.title)
                            .font(.system(size: 15, weight: .semibold))
                            .lineLimit(1)
                        Text("\(context.attributes.platform) · \(context.state.state)")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    Text(countText(context.state.done, context.state.total))
                        .font(.system(size: 16, weight: .semibold))
                        .monospacedDigit()
                }

                ProgressView(value: progress(context.state.done, context.state.total))
                    .tint(context.state.state == "已保存到相册" ? .green : .accentColor)
            }
            .padding(16)
            .activityBackgroundTint(Color(.secondarySystemBackground))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(.tint)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    Text(countText(context.state.done, context.state.total))
                        .font(.system(size: 20, weight: .semibold))
                        .monospacedDigit()
                }

                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.state)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: progress(context.state.done, context.state.total))
                            .tint(.accentColor)
                        Text(context.attributes.title.isEmpty ? context.attributes.platform : context.attributes.title)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.top, 2)
                }
            } compactLeading: {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(.tint)
            } compactTrailing: {
                Text(countText(context.state.done, context.state.total))
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
            } minimal: {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(.tint)
            }
            .keylineTint(.accentColor)
        }
    }

    private func countText(_ done: Int, _ total: Int) -> String {
        if total <= 0 { return "" }
        return "\(done)/\(total)"
    }

    private func progress(_ done: Int, _ total: Int) -> Double {
        guard total > 0 else { return 0 }
        return min(1, max(0, Double(done) / Double(total)))
    }
}
