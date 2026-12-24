import CodexBarCore
import SwiftUI
import WidgetKit

@main
struct CodexBarWidgetBundle: WidgetBundle {
    var body: some Widget {
        CodexBarSwitcherWidget()
        CodexBarUsageWidget()
        CodexBarHistoryWidget()
        CodexBarCompactWidget()
        CodexBarBurnDownWidget()
        CodexBarCombinedBurnDownWidget()
        CodexBarAccountUsageWidget()
        CodexBarAccountsWidget()
        AIOverviewWidget()
    }
}

struct CodexBarSwitcherWidget: Widget {
    static let kind = "CodexBarSwitcherWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(
            kind: Self.kind,
            provider: CodexBarSwitcherTimelineProvider())
        { entry in
            CodexBarSwitcherWidgetView(entry: entry)
        }
        .configurationDisplayName(Text(W("CodexBar Switcher")))
        .description(Text(W("Usage widget with a provider switcher.")))
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct CodexBarUsageWidget: Widget {
    private let kind = "CodexBarUsageWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: self.kind,
            intent: ProviderSelectionIntent.self,
            provider: CodexBarTimelineProvider())
        { entry in
            CodexBarUsageWidgetView(entry: entry)
        }
        .configurationDisplayName(Text(W("CodexBar Usage")))
        .description(Text(W("Session and weekly usage with credits and costs.")))
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct CodexBarHistoryWidget: Widget {
    private let kind = "CodexBarHistoryWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: self.kind,
            intent: ProviderSelectionIntent.self,
            provider: CodexBarTimelineProvider())
        { entry in
            CodexBarHistoryWidgetView(entry: entry)
        }
        .configurationDisplayName(Text(W("CodexBar History")))
        .description(Text(W("Usage history chart with recent totals.")))
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

struct CodexBarCompactWidget: Widget {
    private let kind = "CodexBarCompactWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: self.kind,
            intent: CompactMetricSelectionIntent.self,
            provider: CodexBarCompactTimelineProvider())
        { entry in
            CodexBarCompactWidgetView(entry: entry)
        }
        .configurationDisplayName(Text(W("CodexBar Metric")))
        .description(Text(W("Compact widget for credits or cost.")))
        .supportedFamilies([.systemSmall])
    }
}

enum BurnDownWidgetBackgroundConfiguration {
    static let isRemovable = true
}

struct CodexBarBurnDownWidget: Widget {
    private let kind = "CodexBarBurnDownWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: self.kind,
            intent: BurnDownSelectionIntent.self,
            provider: BurnDownTimelineProvider())
        { entry in
            BurnDownWidgetView(entry: entry)
        }
        .configurationDisplayName(Text(W("CodexBar Burn Down")))
        .description(Text(W("Remaining budget compared with an ideal steady burn rate.")))
        .supportedFamilies([.systemMedium])
        .containerBackgroundRemovable(BurnDownWidgetBackgroundConfiguration.isRemovable)
    }
}

private struct AIOverviewWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "CodexBarAIOverview", provider: AIOverviewTimeline()) { entry in
            AIOverviewView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("AI 用量总览")
        .description("Codex 编程额度、Gemini App 聊天额度和 DeepSeek API 余额。")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

private struct AIOverviewEntry: TimelineEntry {
    let date: Date
    let overview: AIOverview
}

private struct AIOverviewTimeline: TimelineProvider {
    func placeholder(in context: Context) -> AIOverviewEntry {
        self.entry(from: WidgetPreviewData.emptySnapshot())
    }

    func getSnapshot(in context: Context, completion: @escaping (AIOverviewEntry) -> Void) {
        completion(context.isPreview ? self.placeholder(in: context) : self.currentEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<AIOverviewEntry>) -> Void) {
        let first = self.currentEntry()
        // Schedule the stale labels even if the app exits or a refresh is delayed.
        let changes = Set(first.overview.rows.compactMap(\.expiresAt).filter { $0 > first.date })
        let updates = changes.sorted().map { AIOverviewEntry(date: $0, overview: first.overview) }
        // Retry transient snapshot read failures even if the host suppresses an unchanged write.
        let retry = first.date.addingTimeInterval(15 * 60)
        completion(Timeline(entries: [first] + updates, policy: .after(retry)))
    }

    private func currentEntry() -> AIOverviewEntry {
        self.entry(from: WidgetSnapshotStore.load() ?? WidgetPreviewData.emptySnapshot())
    }

    private func entry(from snapshot: WidgetSnapshot) -> AIOverviewEntry {
        AIOverviewEntry(
            date: Date(),
            overview: AIOverview(snapshot: snapshot, maxAge: WidgetFreshness.staleThreshold))
    }
}

private struct AIOverviewView: View {
    @Environment(\.widgetFamily) private var family
    let entry: AIOverviewEntry

    private var large: Bool { self.family == .systemLarge }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(self.entry.overview.rows, id: \.title) { row in
                self.section(row)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                Divider()
            }
            Label(AIOverview.notice, systemImage: "info.circle")
                .font(.system(size: self.large ? 12 : 10))
                .foregroundStyle(.secondary)
                .padding(.top, self.large ? 9 : 4)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .monospacedDigit()
    }

    private func section(_ row: AIOverview.Row) -> some View {
        let expired = row.expired(at: self.entry.date)
        return VStack(alignment: .leading, spacing: self.large ? 8 : 2) {
            HStack(spacing: 4) {
                Text(row.title)
                    .font(.system(size: self.large ? 15 : 12, weight: .semibold))
                    .layoutPriority(1)
                Spacer(minLength: 2)
                if let date = row.updatedAt {
                    if expired {
                        Text("已过期").bold().foregroundStyle(.orange)
                    }
                    Text(self.timestamp(date))
                        .foregroundStyle(.secondary)
                }
            }
            .font(.system(size: self.large ? 11 : 10))

            if row.quotas.isEmpty {
                Text(row.balance ?? AIOverview.unavailable)
                    .font(.system(size: self.large && row.balance != nil ? 21 : (self.large ? 14 : 11),
                                  weight: .medium))
                    .foregroundStyle(row.balance == nil || expired ? Color.secondary : Color.primary)
            } else {
                HStack(spacing: self.large ? 12 : 6) {
                    ForEach(row.quotas, id: \.label) { quota in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(quota.label)剩余 \(quota.value)")
                                .font(.system(size: self.large ? 14 : 11, weight: .medium))
                            if self.large {
                                ProgressView(value: quota.remaining, total: 100)
                                    .progressViewStyle(.linear)
                                    .tint(expired ? Color.secondary : Color.accentColor)
                                if let reset = quota.reset {
                                    Text(reset.formatted(.dateTime.month(.twoDigits).day().hour().minute()) + " 重置")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .foregroundStyle(expired ? Color.secondary : Color.primary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func timestamp(_ date: Date) -> String {
        "更新 " + date.formatted(.dateTime.month(.twoDigits).day().hour().minute())
    }
}

struct CodexBarCombinedBurnDownWidget: Widget {
    private let kind = "CodexBarCombinedBurnDownWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: self.kind,
            intent: BurnProviderSelectionIntent.self,
            provider: CombinedBurnDownTimelineProvider())
        { entry in
            CombinedBurnDownWidgetView(entry: entry)
        }
        .configurationDisplayName(Text(W("CodexBar Burn Down (Combined)")))
        .description(Text(W("Two quota burn-down charts in one tile.")))
        .supportedFamilies([.systemMedium])
        .containerBackgroundRemovable(BurnDownWidgetBackgroundConfiguration.isRemovable)
    }
}
