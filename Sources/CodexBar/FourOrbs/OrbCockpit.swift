import CodexBarCore
import Foundation

/// A single local GetUserStatus response. No process discovery, profile, raw
/// payload, email, user-provided label or error text is retained in a reading.
enum OrbCockpit {
    enum Issue: Error, Equatable, Sendable {
        case locked, identity, denied, transport, invalid, missing, conflict, expired
        case absent, ambiguous, noIssuer, certificate, spent, changed, redirect
        var message: String {
            switch self {
            case .locked: "L01 · 真实连接未授权"
            case .identity: "L02 · 无法验证本机服务身份"
            case .denied: "L03 · 本机会话未通过验证"
            case .transport: "L04 · 本机服务无响应或请求失败"
            case .invalid: "L05 · 响应格式或数值无效"
            case .missing: "L06 · 缺少完整的剩余比例"
            case .conflict: "L07 · 分组、周期或数值冲突"
            case .expired: "L08 · 数据已过期"
            case .absent: "L09 · 未找到符合要求的运行中服务"
            case .ambiguous: "L10 · 多个应用、服务或监听端口，无法唯一定位"
            case .noIssuer: "L11 · 缺少可信证书指纹或受支持的本机会话授权来源"
            case .certificate: "L12 · 证书信任、地址或独立指纹核验失败"
            case .spent: "L13 · 本次验证已结束，请退出验证版"
            case .changed: "L14 · 服务身份或端口发生变化"
            case .redirect: "L15 · 已拒绝重定向"
            }
        }
    }
    enum Kind: Sendable { case groups, models }
    struct Measurement: Sendable {
        let name: String
        let percent: Double
        let reset: Date?
    }
    struct Result: Sendable {
        let kind: Kind
        let values: [Measurement]
        let readAt: Date

        func reading(at now: Date, simulated: Bool) -> UsageOrbReading {
            var r = UsageOrbReading(provider: .antigravity, source: OrbCockpit.title(simulated), timestamp: readAt)
            guard readAt <= now, !values.contains(where: { ($0.reset ?? .distantFuture) <= now }) else {
                r.status = "已过期"
                r.notes = [Issue.expired.message]
                return r
            }
            r.percent = values.map(\.percent).min()
            let level = r.band == .low ? "低" : r.band == .medium ? "中" : "高"
            r.status = (simulated ? "合成 · " : "") + (kind == .models ? "单模型 · " : "分组 · ") + level
            r.notes = values.map { $0.name + " · " + UsageOrbReading.formatted($0.percent) }
            r.notes.append(kind == .groups ? "球心取两组四项最低剩余比例。" :
                "仅取已识别模型的最低剩余比例，不能代表两组四项。周期未知。")
            r.notes.append(simulated ? "合成演示 · 非真实额度" : "手动读取本机服务，可能是缓存。未核实与桌面版一致。")
            return r
        }
    }
    static func title(_ simulated: Bool) -> String {
        simulated ? "Antigravity · 本地合成测试" : "Antigravity · 本地服务"
    }

    // Decode only fields used for presentation. Never use account details
    // or an unrelated model's context/token count to fill a missing quota.
    private struct Envelope: Decodable {
        let userStatus: Status
        let quotaSummary: Summary?
        let error: Rejected?
        let code: Int?
        struct Rejected: Decodable {}
    }
    private struct Status: Decodable {
        let quotaSummary: Summary?
        let cascadeModelConfigData: Models?
    }
    private struct Summary: Decodable { let groups: [Group] }
    private struct Group: Decodable {
        let name, displayName: String?
        let buckets: [Bucket]
    }
    private struct Bucket: Decodable {
        let id, bucketId, window, quotaBucketType: String?
        let remainingFraction, remainingAmount: Decimal?
        let disabled: Bool?
        let resetTime: String?
    }
    private struct Models: Decodable { let clientModelConfigs: [Model] }
    private struct Model: Decodable { let label: String?; let quotaInfo: Bucket? }

    private static func normalized(_ s: String) -> String {
        s.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
    }
    private static func family(_ raw: String) throws -> String {
        switch normalized(raw) {
        case "gemini", "gemini models", "gemini 模型": "Gemini"
        case "3p", "third-party", "claude-gpt", "claude/gpt", "claude & gpt", "claude and gpt",
             "claude and gpt models", "claude & gpt models", "claude 与 gpt 模型": "Claude/GPT"
        default: throw Issue.invalid
        }
    }
    private static func period(_ b: Bucket, family: String) throws -> String {
        var hints = Set<String>()
        for id in [b.id, b.bucketId].compactMap({ $0 }).map(normalized) {
            let prefixes = family == "Gemini" ? ["gemini-"] : ["3p-", "third-party-", "claude-gpt-"]
            guard let prefix = prefixes.first(where: { id.hasPrefix($0) }) else { throw Issue.conflict }
            hints.insert(String(id.dropFirst(prefix.count)))
        }
        for hint in [b.window, b.quotaBucketType].compactMap({ $0 }) { hints.insert(normalized(hint)) }
        // Short/long alone do not establish the duration of a quota window.
        guard !hints.isDisjoint(with: ["5h", "five-hour", "5-hour", "weekly"]) else { throw Issue.missing }
        let periods = try Set(hints.map { hint -> String in
            switch hint {
            case "5h", "five-hour", "5-hour", "short-term": "5 小时"
            case "weekly", "long-term": "每周"
            default: throw Issue.invalid
            }
        })
        guard periods.count == 1, let value = periods.first else { throw Issue.conflict }
        return value
    }
    private static func value(_ b: Bucket, name: String, now: Date) throws -> Measurement {
        guard b.disabled != true, let fraction = b.remainingFraction else { throw Issue.missing }
        guard b.remainingAmount == nil, fraction.isFinite, (0...1).contains(fraction) else { throw Issue.invalid }
        var reset: Date?
        if let raw = b.resetTime {
            guard let parsed = (try? Date(raw, strategy: .iso8601)) ??
                    (try? Date(raw, strategy: .iso8601.time(includingFractionalSeconds: true)))
            else { throw Issue.invalid }
            // An untouched window can report the Unix epoch as "no reset".
            if parsed.timeIntervalSince1970 != 0 {
                guard parsed > now else { throw Issue.expired }
                reset = parsed
            }
        }
        // Scale before converting to binary. A Double product such as
        // 0.29 * 100 may otherwise be truncated to 28 by the menu bar.
        let percent = NSDecimalNumber(decimal:fraction * 100).doubleValue
        guard percent.isFinite, (0...100).contains(percent) else { throw Issue.invalid }
        return Measurement(name:name, percent:percent, reset:reset)
    }
    private static func groups(_ summary: Summary, now: Date) throws -> Result {
        guard summary.groups.count == 2 else { throw Issue.missing }
        var found: [String:Measurement] = [:]
        for group in summary.groups {
            let names = try Set([group.name, group.displayName].compactMap { $0 }.map(family))
            guard names.count == 1, let name = names.first else { throw Issue.conflict }
            guard group.buckets.count == 2 else { throw Issue.missing }
            for b in group.buckets {
                let key = name + " · " + (try period(b, family:name))
                guard found[key] == nil else { throw Issue.conflict }
                found[key] = try value(b, name:key, now:now)
            }
        }
        let order = ["Gemini · 5 小时","Gemini · 每周","Claude/GPT · 5 小时","Claude/GPT · 每周"]
        let rows = order.compactMap { found[$0] }
        guard rows.count == 4 else { throw Issue.conflict }
        return Result(kind:.groups, values:rows, readAt:now)
    }

    // Foundation may collapse duplicate JSON keys. Count structural object
    // members outside strings before trusting either decoder's projection.
    private static func checkShape(_ data: Data) throws {
        var quoted = false, escape = false, members = 0, depth = 0
        for byte in data {
            if quoted {
                if escape { escape = false }
                else if byte == 92 { escape = true }
                else if byte == 34 { quoted = false }
            } else {
                switch byte {
                case 34: quoted = true
                case 58: members += 1
                case 123,91: depth += 1
                case 125,93: depth -= 1
                default: break
                }
                guard (0...32).contains(depth), members <= 16384 else { throw Issue.invalid }
            }
        }
        guard !quoted, depth == 0,
              let root = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let user = root["userStatus"] as? [String:Any] else { throw Issue.invalid }
        func count(_ value:Any) -> Int {
            if let object = value as? [String:Any] {
                return object.values.reduce(object.count) { $0 + count($1) }
            }
            if let list = value as? [Any] { return list.reduce(0) { $0 + count($1) } }
            return 0
        }
        guard count(root) == members else { throw Issue.conflict }
        guard !(root["quotaSummary"] is NSNull), !(user["quotaSummary"] is NSNull),
              root["status"] == nil || root["status"] as? String == "SUCCESS" else { throw Issue.invalid }
    }

    static func parse(_ data: Data, now: Date) throws -> Result {
        guard (1...OrbCockpitClient.limit).contains(data.count) else { throw Issue.invalid }
        try checkShape(data)
        guard let e = try? JSONDecoder().decode(Envelope.self, from:data),
              e.error == nil, (e.code ?? 0) == 0 else { throw Issue.invalid }
        guard e.userStatus.quotaSummary == nil || e.quotaSummary == nil else { throw Issue.conflict }
        if let summary = e.userStatus.quotaSummary ?? e.quotaSummary { return try groups(summary, now:now) }
        // Only use model-level quota when no group summary was supplied.
        guard let models = e.userStatus.cascadeModelConfigData?.clientModelConfigs, models.count <= 128
        else { throw Issue.missing }
        var rows: [Measurement] = []
        var seen = Set<String>()
        for model in models {
            guard let raw = model.label, let b = model.quotaInfo, b.disabled != true else { continue }
            let label = normalized(raw)
            guard let brand = ["Gemini", "Claude", "GPT"].first(where: {
                label == $0.lowercased() || label.hasPrefix($0.lowercased() + " ") || label.hasPrefix($0.lowercased() + "-")
            }) else { continue }
            guard seen.insert(label).inserted else { throw Issue.conflict }
            rows.append(try value(b, name:brand + " · 模型 \(rows.count + 1)", now:now))
        }
        guard !rows.isEmpty else { throw Issue.missing }
        return Result(kind:.models, values:rows, readAt:now)
    }
}
