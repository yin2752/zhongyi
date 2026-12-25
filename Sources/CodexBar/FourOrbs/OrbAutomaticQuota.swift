import CodexBarCore
import Foundation

extension OrbSample {
    static func antigravityCLI(_ data: Data, at date: Date) throws -> Self {
        let snapshot = try AntigravityOrbCLI.parse(data, at: date)
        let rows = (snapshot.extraRateWindows ?? []).compactMap { item -> WidgetSnapshot.WidgetUsageRowSnapshot? in
            guard item.usageKnown, AntigravityStatusSnapshot.isQuotaSummaryWindowID(item.id) else { return nil }
            return .init(id: item.id, title: item.title, percentLeft: item.window.remainingPercent, window: item.window)
        }
        guard !rows.isEmpty else { throw AntigravityOrbCLI.Failure.noMeasurement }
        return Self(provider: .antigravity, source: "cli", snapshot: snapshot, rows: rows)
    }
}

/// Only the selected CLI source gets a deadline. No elapsed-time catch-up requests on wake.
@MainActor final class OrbAutomaticQuota {
    typealias Query = @Sendable () async throws -> Data
    let query: Query
    let now: () -> Date
    static let defaultInterval: TimeInterval = 60
    static let failureRetryInterval: TimeInterval = 20
    static let staleThreshold: TimeInterval = 30 * 60
    private(set) var interval: TimeInterval
    private(set) var due: Date?
    private(set) var failure: AntigravityOrbCLI.Failure?

    init(query: @escaping Query, now: @escaping () -> Date, interval: TimeInterval = OrbAutomaticQuota.defaultInterval) {
        self.query = query
        self.now = now
        self.interval = max(15, interval)
    }

    func updateInterval(_ newInterval: TimeInterval) {
        let clamped = max(15, newInterval)
        self.interval = clamped
        if let existingDue = self.due, self.failure == nil {
            let maxAllowedDue = self.now().addingTimeInterval(clamped)
            if existingDue > maxAllowedDue {
                self.due = maxAllowedDue
            }
        }
    }

    func started() {
        due = nil
        failure = nil
    }

    func finished(_ error: AntigravityOrbCLI.Failure?) {
        failure = error
        // Retry promptly (20s) on failure (e.g. network reconnecting after screen wake), else at configured interval.
        due = now().addingTimeInterval(error == nil ? self.interval : Self.failureRetryInterval)
    }

    func reading(_ sample: OrbSample?, at date: Date, pending: Bool) -> UsageOrbReading {
        var r = UsageOrbReading(provider: .antigravity, source: "Antigravity · agy CLI", timestamp: nil)
        if let sample {
            r = sample.reading(at: date)
            if date.timeIntervalSince(sample.snapshot.updatedAt) >= Self.staleThreshold {
                r.percent = nil
                r.windows = []
                r.status = "已过期"
                r.notes = ["上次读数已失效，等待刷新。"]
            }
        } else if let failure {
            r.status = "查询失败"
            switch failure {
            case .unavailable: r.notes = ["未找到 agy CLI（请确认已安装 Gemini.app 或 agy）。"]
            case .unsupported: r.notes = ["无法确认 agy 版本达到 1.5.22。"]
            case .noMeasurement:
                r.status = "暂无数据"
                r.notes = ["没有有效的剩余比例，未将次数换算为额度。"]
            case .queryFailed: r.notes = ["官方 CLI 查询未成功，请确认 Antigravity 登录状态后重试。"]
            }
        } else { r.status = "读取中" }
        r.notes.insert(pending ? "正在查询官方 agy CLI…" : (failure == nil
            ? "官方 agy CLI 实时额度"
            : "点击「立即刷新」重试，或稍后自动重试。"), at: 0)
        return r
    }
}
