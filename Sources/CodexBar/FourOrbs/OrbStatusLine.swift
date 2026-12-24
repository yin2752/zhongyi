import CodexBarCore
import Foundation

/// Only CodexBar's reduced, numeric snapshot. Never decode a raw CLI event here.
enum OrbStatusLine {
    static let lifetime: TimeInterval = 15 * 60
    private typealias Row = WidgetSnapshot.WidgetUsageRowSnapshot
    private struct Cache: Decodable {
        let capturedAt: Double // JSONEncoder's seconds since 2001, not Unix time.
        let quota: [String: [String: Double]]
    }

    // Exact spellings only. The callback's family aliases do not establish
    // the identity of the CLI user or a link to a particular desktop session.
    private enum Slot: String, CaseIterable {
        case geminiFive = "gemini-5h", geminiWeek = "gemini-weekly"
        case partnerFive = "3p-5h", partnerWeek = "3p-weekly"

        init?(key: String) {
            guard key.utf8.allSatisfy({ $0 < 128 }) else { return nil }
            let normalized = key.lowercased().replacingOccurrences(of:"_", with:"-")
            let aliases = ["gemini", "3p", "third-party", "claude-gpt"]
            guard let family = aliases.first(where:{ normalized.hasPrefix($0 + "-") }) else { return nil }
            let cadence = normalized.dropFirst(family.count + 1)
            let gemini = family == "gemini"
            switch cadence {
            case "5h", "5-hour", "five-hour": self = gemini ? .geminiFive : .partnerFive
            case "weekly": self = gemini ? .geminiWeek : .partnerWeek
            default: return nil
            }
        }

        var weekly: Bool { self == .geminiWeek || self == .partnerWeek }
        var title: String {
            let family = self == .geminiFive || self == .geminiWeek ? "Gemini" : "Claude/GPT"
            return family + (weekly ? " · 每周" : " · 5 小时")
        }
    }

    static func parse(_ data: Data, now: Date) throws -> OrbSample {
        let invalid = OrbSource.SnapshotIssue.invalid
        guard (1...8192).contains(data.count),
              let json = String(data:data, encoding:.utf8), !json.contains("\\"),
              json.range(of:#",\s*}"#, options:.regularExpression) == nil,
              let cache = try? JSONDecoder().decode(Cache.self, from:data),
              cache.capturedAt.isFinite, cache.capturedAt >= 0,
              cache.capturedAt <= now.timeIntervalSinceReferenceDate,
              cache.quota.count == Slot.allCases.count else { throw invalid }

        // Only objects with plain ASCII keys and numeric leaves are allowed.
        // Each member therefore contributes exactly one colon. Reject duplicate
        // keys collapsed by JSONDecoder and unrecognised top-level fields.
        let members = 2 + cache.quota.count + cache.quota.values.reduce(0) { $0 + $1.count }
        guard json.count(where:{ $0 == ":" }) == members else { throw invalid }
        let captured = Date(timeIntervalSinceReferenceDate:cache.capturedAt)
        var rows: [Slot:Row] = [:]
        for (key, fields) in cache.quota {
            guard let slot = Slot(key:key), rows[slot] == nil,
                  fields.keys.allSatisfy({ $0 == "fraction" || $0 == "reset" }),
                  let fraction = fields["fraction"], fraction.isFinite, (0...1).contains(fraction)
            else { throw invalid }
            let reset = fields["reset"].map { Date(timeIntervalSinceReferenceDate:$0) }
            if let reset {
                guard reset > captured, reset < Date.distantFuture else { throw invalid }
            }
            let window = RateWindow(usedPercent:100 - fraction * 100, windowMinutes:slot.weekly ? 10080 : 300,
                                    resetsAt:reset, resetDescription:nil)
            guard fraction == 0 || window.remainingPercent > 0 else { throw invalid }
            rows[slot] = Row(id:"antigravity-quota-summary-" + slot.rawValue, title:slot.title,
                             percentLeft:window.remainingPercent, window:window)
        }
        let ordered = Slot.allCases.compactMap { rows[$0] }
        guard ordered.count == Slot.allCases.count else { throw invalid }
        return OrbSample(provider:.antigravity, source:"statusline",
                         snapshot:.init(primary:ordered.first?.window, secondary:nil, updatedAt:captured),
                         rows:ordered)
    }
}
