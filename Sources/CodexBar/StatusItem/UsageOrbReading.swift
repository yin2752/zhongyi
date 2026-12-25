import CodexBarCore
import Foundation

enum AntigravityDisplayMetric: String, CaseIterable, Sendable {
    case geminiMin
    case gemini5h
    case geminiWeekly
    case allMin
    case claudeMin

    var menuTitle: String {
        switch self {
        case .geminiMin: "Gemini 最低（5小时/每周 · 默认）"
        case .gemini5h: "仅 Gemini · 5小时"
        case .geminiWeekly: "仅 Gemini · 每周"
        case .allMin: "全部四项最低（含 Claude/GPT）"
        case .claudeMin: "仅 Claude/GPT 最低"
        }
    }

    var shortCaption: String {
        switch self {
        case .geminiMin: "官方 agy CLI · Gemini"
        case .gemini5h: "官方 agy CLI · Gemini 5小时"
        case .geminiWeekly: "官方 agy CLI · Gemini 每周"
        case .allMin: "官方 agy CLI · 全部最低"
        case .claudeMin: "官方 agy CLI · Claude/GPT"
        }
    }

    func matches(_ window: UsageOrbReading.QuotaWindow) -> Bool {
        let id = window.id.lowercased()
        let title = window.title.lowercased()
        let isGemini = id.contains("gemini") || (title.contains("gemini") && !title.contains("claude") && !title.contains("gpt"))
        let isClaude = id.contains("3p") || id.contains("claude") || id.contains("gpt") || title.contains("claude") || title.contains("gpt")
        let is5h = id.contains("5h") || id.contains("session") || title.contains("5小时") || title.contains("5-hour")
        let isWeekly = id.contains("weekly") || title.contains("每周")

        switch self {
        case .geminiMin: return isGemini
        case .gemini5h: return isGemini && is5h
        case .geminiWeekly: return isGemini && isWeekly
        case .allMin: return true
        case .claudeMin: return isClaude
        }
    }
}

struct UsageOrbReading: Equatable, Sendable {
    enum Band: Equatable { case low, medium, high, neutral }
    struct QuotaWindow: Equatable, Sendable, Identifiable {
        let id: String
        let title: String
        let remainingPercent: Double
        let resetsAt: Date?

        var band: Band {
            if self.remainingPercent < 30 { return .low }
            return self.remainingPercent < 70 ? .medium : .high
        }

        var formattedPercent: String {
            UsageOrbReading.formatted(self.remainingPercent)
        }

        var compactPercent: String {
            if self.remainingPercent > 999 { return "999+%" }
            if self.remainingPercent > 0, self.remainingPercent < 1 { return "<1%" }
            return "\(Int(self.remainingPercent.rounded(.down)))%"
        }
    }

    static let order: [UsageProvider] = [.gemini, .antigravity, .codex, .deepseek]
    let provider: UsageProvider
    let source: String
    let timestamp: Date?
    var percent: Double?
    var walletLine: String?
    var status = "暂无数据"
    var windows: [QuotaWindow] = []
    var notes: [String] = []

    var name: String {
        switch self.provider {
        case .gemini: "Gemini"
        case .antigravity: "Antigravity"
        case .codex: "Codex"
        case .deepseek: "DeepSeek"
        default: self.provider.rawValue
        }
    }

    var band: Band {
        guard let value = self.percent else { return .neutral }
        if value < 30 { return .low }
        return value < 70 ? .medium : .high
    }

    // Never round across a warning boundary or turn a small positive remainder into zero.
    var compact: String {
        guard let value = self.percent else { return "—" }
        if value > 999 { return "999+" }
        if value > 0, value < 1 { return "<1" }
        return String(Int(value.rounded(.down)))
    }

    var compactWidgetPercent: String {
        guard let value = self.percent else { return "—" }
        if value > 999 { return "999+%" }
        if value > 0, value < 1 { return "<1%" }
        return "\(Int(value.rounded(.down)))%"
    }

    static func formatted(_ value: Double) -> String {
        if value > 0, value < 0.01 { return "<0.01%" }
        let number = value.formatted(.number.precision(.fractionLength(0...2)).rounded(rule: .down))
        return number + "%"
    }

    static func localizedWindowTitle(_ raw: String) -> String {
        switch raw {
        case "Gemini 5-hour": "Gemini · 5小时"
        case "Gemini weekly": "Gemini · 每周"
        case "Claude/GPT 5-hour": "Claude/GPT · 5小时"
        case "Claude/GPT weekly": "Claude/GPT · 每周"
        case "300 分钟": "5 小时"
        case "10080 分钟": "每周"
        default:
            raw
                .replacingOccurrences(of: "5-hour", with: "5小时")
                .replacingOccurrences(of: "weekly", with: "每周")
        }
    }

    static func resetCountdown(to reset: Date, from now: Date) -> String {
        let totalSeconds = Int(reset.timeIntervalSince(now))
        guard totalSeconds > 0 else { return "即将重置" }
        let totalMinutes = max(1, totalSeconds / 60)
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let minutes = totalMinutes % 60
        if days > 0 {
            return hours > 0 ? "\(days)天\(hours)时后" : "\(days)天后"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours)时\(minutes)分后" : "\(hours)小时后"
        }
        return "\(minutes)分后"
    }

    var value: String { self.percent.map(Self.formatted) ?? "—" }

    func applyingAntigravityMetric(_ metric: AntigravityDisplayMetric) -> UsageOrbReading {
        guard self.provider == .antigravity, !self.windows.isEmpty else { return self }
        let matched = self.windows.filter { metric.matches($0) }
        let pool = matched.isEmpty ? self.windows : matched
        guard let minimum = pool.map(\.remainingPercent).min() else { return self }
        var updated = UsageOrbReading(
            provider: self.provider,
            source: metric.shortCaption,
            timestamp: self.timestamp,
            percent: minimum,
            walletLine: self.walletLine,
            status: self.status,
            windows: self.windows,
            notes: self.notes)
        switch updated.band {
        case .low: updated.status = "低 · <30%"
        case .medium: updated.status = "中 · 30–<70%"
        case .high: updated.status = "高 · ≥70%"
        case .neutral: break
        }
        return updated
    }

    static func make(
        _ provider: UsageProvider, source: String?, snapshot: UsageSnapshot?,
        rows: [WidgetSnapshot.WidgetUsageRowSnapshot], now: Date, captured: Date? = nil, failed: Bool = false)
        -> Self
    {
        let line = provider == .antigravity && source == "statusline"
        let time = line ? captured : snapshot?.updatedAt
        let caption: String = switch provider {
        case .gemini: "App 聊天额度"
        case .antigravity: line ? "agy · statusLine" : (source == "cli" ? "官方 agy CLI" : "无实测配额")
        case .codex: "编程额度" + (["pat", "oauth", "codex-cli", "web"].contains(source ?? "")
            ? " · " + (source ?? "").uppercased() : "")
        case .deepseek: source == "web" ? "开放平台 · API 余额" : "API 余额"
        default: "未知来源"
        }
        let unsupported = (provider == .gemini && source != GeminiProviderDescriptor.webSourceLabel) ||
            (provider == .antigravity && !line && source != "cli")
        var result = Self(provider: provider, source: caption, timestamp: unsupported ? nil : time)
        if provider == .codex { result.notes.append("ChatGPT 普通聊天额度目前不可用。") }
        if provider == .deepseek {
            result.notes.append("¥100 = 100% 是用户基准，非官方配额。DeepSeek 普通聊天额度目前不可用。")
        }
        if provider == .gemini, source != GeminiProviderDescriptor.webSourceLabel {
            result.notes.append("需要 Gemini App 用量，CLI 额度不计入。")
            return result
        }
        if provider == .antigravity, !line, source != "cli" {
            result.notes.append("离线对话次数不能换算成配额。")
            return result
        }
        guard let snapshot else { return result }
        guard let time, time <= now.addingTimeInterval(60) else {
            result.status = "时间未知"
            return result
        }
        let stale = failed || now.timeIntervalSince(time) >= 86400
        if provider == .deepseek {
            guard let wallet = snapshot.deepSeekWallet else {
                result.status = stale ? "已过期" : (snapshot.primary == nil ? "暂无数据" : "余额或币种未知")
                return result
            }
            let amount = wallet.amount.formatted(.number.precision(.fractionLength(2...8)))
            let prefix = wallet.currency == "CNY" ? "¥" : ""
            result.walletLine = "\(stale ? "上次余额" : "余额") \(prefix)\(amount) \(wallet.currency)"
            if let walletLine = result.walletLine { result.notes.insert(walletLine, at: 0) }
            if stale { result.status = "已过期" }
            else if wallet.currency != "CNY" { result.status = "不换汇"; result.notes.append("非人民币余额不计算百分比。") }
            else if wallet.amount < 0 { result.status = "欠费" }
            else if !wallet.available && wallet.amount > 0 { result.status = "API 不可用" }
            else { result.percent = wallet.amount }
        } else {
            var rawWindows: [(String, String, RateWindow?)] = []
            switch provider {
            case .gemini:
                if snapshot.primary?.windowMinutes == 300 { rawWindows.append(("gemini-5h", "5 小时", snapshot.primary)) }
                if snapshot.secondary?.windowMinutes == 10080 { rawWindows.append(("gemini-weekly", "每周", snapshot.secondary)) }
            case .codex:
                for row in rows where ["session", "weekly", "monthly"].contains(row.id) {
                    rawWindows.append((row.id, Self.localizedWindowTitle(row.title), row.percentLeft == nil ? nil : row.window))
                }
            case .antigravity:
                for row in rows {
                    if row.id.hasPrefix("antigravity-quota-summary-") ||
                        row.id.hasPrefix("antigravity-compact-fallback-")
                    {
                        rawWindows.append((row.id, Self.localizedWindowTitle(row.title), row.percentLeft == nil ? nil : row.window))
                    } else if row.id == "primary", snapshot.primary != nil {
                        rawWindows.append((row.id, Self.localizedWindowTitle(row.title), snapshot.primary))
                    } else if row.id == "secondary", snapshot.secondary != nil {
                        rawWindows.append((row.id, Self.localizedWindowTitle(row.title), snapshot.secondary))
                    }
                }
            default: break
            }
            var measured: [Double] = []
            var parsedWindows: [QuotaWindow] = []
            var resetPassed = false
            for (winID, title, candidate) in rawWindows {
                guard let window = candidate?.measured, (0...100).contains(window.usedPercent) else {
                    result.notes.append(title + " · 未知")
                    continue
                }
                // Only invalidate a cached reading when a future reset time has passed since fetch.
                // A reset timestamp already <= fetch time (e.g. an untouched 0% Gemini window) is not stale.
                let effectiveReset = window.resetsAt.flatMap { $0 > time ? $0 : nil }
                if let reset = effectiveReset, reset <= now { resetPassed = true }
                let resetText = effectiveReset.map { " · 重置 " + $0.formatted(date: .numeric, time: .shortened) } ?? ""
                measured.append(window.remainingPercent)
                parsedWindows.append(QuotaWindow(
                    id: winID,
                    title: title,
                    remainingPercent: window.remainingPercent,
                    resetsAt: effectiveReset))
                result.notes.append(title + " · " + Self.formatted(window.remainingPercent) + resetText)
            }
            if stale || resetPassed {
                result.status = "已过期"
                result.windows.removeAll()
                result.notes.removeAll()
                if provider == .codex { result.notes.append("ChatGPT 普通聊天额度目前不可用。") }
                result.notes.append("上次读数已失效，等待刷新。")
            } else if let minimum = measured.min() {
                result.percent = minimum
                result.windows = parsedWindows
                result.notes.append("主显比例取各窗口最低剩余值。")
            } else if !rawWindows.isEmpty {
                result.status = "额度未知"
            }
        }
        switch result.band {
        case .low: result.status = "低 · <30%"
        case .medium: result.status = "中 · 30–<70%"
        case .high: result.status = "高 · ≥70%"
        case .neutral: break
        }
        return result
    }
}

extension UsageStore {
    /// In-memory projections only. Do not start a fetch or read the shared container.
    func orbitReadings(at now: Date) -> [UsageOrbReading] {
        let enabled = Set(self.enabledProvidersForDisplay())
        return UsageOrbReading.order.map { provider in
            let id = provider.instanceID
            let snapshot = enabled.contains(id) ? self.snapshot(for: id) : nil
            let rows: [WidgetSnapshot.WidgetUsageRowSnapshot]
            if let snapshot, provider == .codex || provider == .antigravity {
                rows = self.widgetUsageRows(provider: provider, snapshot: snapshot, now: now)
            } else {
                rows = []
            }
            let source = provider == .gemini && self.sourceMode(for: .gemini) != .web
                ? nil : self.lastSourceLabels[id]
            let captured = self.orbitStatusLineTime.flatMap { $0.fetch == snapshot?.updatedAt ? $0.capture : nil }
            return UsageOrbReading.make(
                provider, source: source, snapshot: snapshot, rows: rows, now: now,
                captured: captured, failed: self.isStale(provider: provider))
        }
    }
}
