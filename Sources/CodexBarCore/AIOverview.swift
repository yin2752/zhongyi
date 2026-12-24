import Foundation

/// Only measured values needed by the desktop overview. No account or session data.
public struct AIOverview: Sendable {
    public static let unavailable = "暂无数据"
    public static let notice = "ChatGPT 和 DeepSeek 普通聊天额度目前不可用"

    public struct Quota: Sendable {
        public let label: String
        public let remaining: Double
        public let reset: Date?

        fileprivate init?(_ label: String, _ window: RateWindow?) {
            guard let window = window?.measured, window.usedPercent.isFinite,
                  (0...100).contains(window.usedPercent) else { return nil }
            self.label = label
            self.remaining = window.remainingPercent
            self.reset = window.resetsAt
        }

        public var value: String {
            if self.remaining > 0, self.remaining < 0.1 { return "<0.1%" }
            if self.remaining > 99.9, self.remaining < 100 { return ">99.9%" }
            return self.remaining.formatted(.number.precision(.fractionLength(0...1))) + "%"
        }
    }

    public struct Row: Sendable {
        public let title: String
        public let quotas: [Quota]
        public let balance: String?
        public let updatedAt: Date?
        public let expiresAt: Date?

        fileprivate init(
            _ title: String, entry: WidgetSnapshot.ProviderEntry?, maxAge: TimeInterval,
            quotas: [Quota] = [], balance: String? = nil)
        {
            self.title = title
            self.quotas = quotas
            self.balance = balance
            let time = quotas.isEmpty && balance == nil ? nil : entry?.updatedAt
            self.updatedAt = time
            // A reset invalidates the old reading even if the host has not refreshed yet.
            self.expiresAt = time.map { date in
                (quotas.compactMap(\.reset) + [date.addingTimeInterval(maxAge)]).min() ?? date
            }
        }

        public func expired(at date: Date) -> Bool {
            self.expiresAt.map { date >= $0 } ?? false
        }
    }

    public let rows: [Row]

    public init(snapshot: WidgetSnapshot, maxAge: TimeInterval) {
        func enabled(_ provider: UsageProvider) -> WidgetSnapshot.ProviderEntry? {
            guard snapshot.enabledProviders.contains(provider.instanceID) else { return nil }
            return snapshot.entries.first { $0.provider == provider.instanceID }
        }

        // Respect the host's visible Codex lanes, including plans with a monthly limit.
        let codex = enabled(.codex)
        let lanes = [("session", "会话"), ("weekly", "每周"), ("monthly", "每月")]
        let coding = lanes.compactMap { id, label -> Quota? in
            guard let row = codex?.usageRows?.first(where: { $0.id == id }),
                  let window = row.window, row.percentLeft != nil else { return nil }
            if id == "monthly", window.windowMinutes == nil {
                return Quota("月度点数", window)
            }
            return Quota(window.windowMinutes == 300 ? "5小时" : label, window)
        }

        let gemini = enabled(.gemini)
        var chat: [Quota] = []
        if gemini?.geminiAppUsage == true {
            if let first = gemini?.primary, first.windowMinutes == 300, let quota = Quota("5小时", first) {
                chat.append(quota)
            }
            if let second = gemini?.secondary, second.windowMinutes == 10080, let quota = Quota("每周", second) {
                chat.append(quota)
            }
        }

        // Legacy snapshots could encode an empty wallet list as $0.00.
        let deepSeek = enabled(.deepseek)
        var balance: String?
        if deepSeek?.deepSeekBalanceReported == true,
           let text = deepSeek?.balanceText?.trimmingCharacters(in: .whitespacesAndNewlines),
           text.hasPrefix("$") || text.hasPrefix("¥"),
           let amount = Double(text.dropFirst()), amount.isFinite
        {
            balance = text
        }

        self.rows = [
            Row("Codex 编程额度", entry: codex, maxAge: maxAge, quotas: coding),
            Row("Gemini App 聊天额度", entry: gemini, maxAge: maxAge, quotas: chat),
            Row("DeepSeek API 余额", entry: deepSeek, maxAge: maxAge, balance: balance),
        ]
    }
}
