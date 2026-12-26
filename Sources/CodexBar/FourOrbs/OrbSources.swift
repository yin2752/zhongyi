import CodexBarCore
import Foundation
import Security
#if os(macOS)
import SweetCookieKit
#endif

struct OrbSample: Sendable {
    let provider: UsageProvider
    let source: String
    let snapshot: UsageSnapshot
    var rows: [WidgetSnapshot.WidgetUsageRowSnapshot] = []
    var updatedSecret: String? = nil

    func reading(at now: Date) -> UsageOrbReading {
        var reading = UsageOrbReading.make(provider, source: source, snapshot: snapshot, rows: rows, now: now,
                             captured: snapshot.updatedAt)
        if provider == .antigravity, source == "statusline" {
            let age = now.timeIntervalSince(snapshot.updatedAt)
            let resetPassed = rows.contains { $0.window?.resetsAt.map { $0 <= now } ?? false }
            guard age >= 0, age < OrbStatusLine.lifetime, !resetPassed else {
                var unavailable = UsageOrbReading(provider:provider,source:reading.source,
                                                 timestamp:age >= 0 ? snapshot.updatedAt : nil)
                unavailable.status = age >= 0 ? "快照已过期" : "快照时间无效"
                unavailable.notes = ["采集满 15 分钟或任一窗口已重置后不可用。重读文件不会更新采集时间。"]
                return unavailable
            }
            reading.notes.append("CLI 快照 · 按采集时间显示，未核实与桌面版一致。")
        } else if provider == .antigravity, rows.isEmpty, reading.status == "暂无数据" {
            reading.status = "无比例数据"
            reading.notes.append("快照未提供有效剩余比例。仅有数量时不计算百分比。")
        }
        return reading
    }
}

enum OrbFetchError: Error, Equatable, Sendable {
    case invalidCookieFormat
    case authExpired(Int)
    case verificationRequired
    case rateLimited
    case serverError(Int)
    case noUsageWindows
    case parseError
    case networkError
    case webViewSignInRequired
    case chromeDiskAccessDenied
    case chromeKeychainDenied
    case chromeCookiesUnavailable
    case snapshot(OrbSource.SnapshotIssue)

    var isTransient: Bool {
        switch self {
        case .networkError, .rateLimited, .serverError: true
        default: false
        }
    }

    func message(for provider: UsageProvider) -> (status: String, detail: String) {
        switch self {
        case .invalidCookieFormat:
            return ("Cookie 格式有误", "请粘贴纯 Cookie 值（不含换行，格式如 __Secure-1PSID=...），或改用「从 Chrome 自动同步」。")
        case .authExpired(let code):
            if provider == .gemini {
                return ("Cookie 已失效", "外部手动 Cookie 已被 Google/Chrome 轮换失效（HTTP \(code)）。建议点下方「内置窗口登录 Gemini」，使用独立持久会话长期保活，不再受 Chrome 影响。")
            }
            return ("认证失效", "服务端返回 HTTP \(code)，请检查登录状态或 API Key 后重试。")
        case .verificationRequired:
            return ("需要浏览器验证", "Google 要求验证，请先在 Chrome 打开 gemini.google.com/usage 完成验证后再点击刷新。")
        case .rateLimited:
            return ("请求受限", "接口暂时限流（HTTP 429），稍后将自动重试。")
        case .serverError(let code):
            return ("服务暂不可用", "服务端返回 HTTP \(code)，稍后将自动重试。")
        case .noUsageWindows:
            return ("未找到额度窗口", "已登录但当前 Google 账号未返回 5 小时或每周用量窗口。")
        case .parseError:
            return ("响应解析失败", "接口返回结构变化或非预期内容，请点刷新重试或更新 Cookie。")
        case .networkError:
            return ("网络连接失败", "无法连接到服务端，请检查网络或代理后点击立即刷新。")
        case .webViewSignInRequired:
            return ("需要登录 Gemini", "请点下方「内置窗口登录 Gemini」登录一次 Google 账号。独立持久会话不依赖 Chrome，无需系统磁盘权限，也不会弹钥匙串密码。")
        case .chromeDiskAccessDenied:
            return ("需要完全磁盘访问权限", "macOS 保护了 Chrome 的 Cookie 目录。请点下方「打开磁盘权限」，在「完全磁盘访问权限」中勾选或添加「CodexBar Four Orbs」后重启组件即可自动同步；也可点「更新/切换」改用手动粘贴 Cookie。")
        case .chromeKeychainDenied:
            return ("钥匙串未授权", "读取 Chrome 安全存储需要钥匙串授权。请点「立即刷新」并在系统弹窗点「始终允许」，或改用手动粘贴 Cookie。")
        case .chromeCookiesUnavailable:
            return ("未找到 Chrome 登录态", "未在 Chrome 中找到有效的 gemini.google.com 登录 Cookie。请确认已在 Chrome 登录 gemini.google.com/usage 后重试。")
        case .snapshot(let issue):
            return issue.message
        }
    }
}

enum OrbSource {
    static let webViewSessionSentinel = "__WEBVIEW_PERSISTENT_SESSION__"
    static let chromeSyncSentinel = "__CHROME_AUTO_SYNC__"
    enum Failure: Error { case unavailable }

    static func notice(_ p: UsageProvider) -> String {
        switch p {
        case .gemini: "推荐使用「内置独立登录会话」：仅需在内置窗口登录一次 Google，自动保活，不依赖 Chrome、免全盘权限、零钥匙串弹窗。"
        case .antigravity: "通过本机官方 agy CLI 读取 Antigravity 实时额度。"
        case .codex: "从 ~/.codex/auth.json 读取 Codex OAuth 访问令牌及账户 ID，仅发送到 chatgpt.com/backend-api/wham/usage。不会刷新令牌。"
        case .deepseek: "仅用手动提供的 DeepSeek API Key 请求 api.deepseek.com/user/balance。仅人民币余额按 ¥100 用户基准换算。"
        default: ""
        }
    }

    static func normalizeGeminiCookie(_ raw: String) -> String {
        var s = raw
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("cookie:") {
            s = String(s.dropFirst("cookie:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if s.count >= 2, (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) {
            s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s
    }

    private static let jsURIComponentAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-_.!~*'()")
        return set
    }()

    private static func encodeURIComponent(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: Self.jsURIComponentAllowed) ?? value
    }

    static func geminiURL(prefix: String = "") -> URL {
        let signature = "2/5lDNmBrHIZkSoin7wYb4bP/STTnKMgWgTsrorauoKeg="
        let variables = #"{"g1Request":{"entrypoints":["GEMINI_USAGE_SETTINGS_UPGRADE_BANNER"]},"workspaceRequest":{"recommendationsForSurfaceRequests":[]},"includeUsageLimits":true}"#
        let encodedSig = Self.encodeURIComponent(signature)
        let encodedVars = Self.encodeURIComponent(variables)
        let raw = "https://gemini.google.com\(prefix)/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery?query_signature=\(encodedSig)&variables=\(encodedVars)"
        return URL(string: raw)!
    }

    private enum GeminiParseOutcome {
        case success(OrbSample)
        case authExpired
        case deniedAccount
        case noWindows
        case invalid
    }

    private static func parseGeminiOutcome(_ data: Data, at now: Date) -> GeminiParseOutcome {
        var text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("<") { return .authExpired }
        if text.hasPrefix(")]}'") {
            text = String(text.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let jsonData = text.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: jsonData),
              let results = raw as? [Any]
        else { return .invalid }

        let entries = results.compactMap { $0 as? [String: Any] }
        let viewerEntries = entries.filter { entry in
            guard let dataDict = entry["data"] as? [String: Any] else { return false }
            return dataDict.keys.contains("viewer")
        }
        guard !viewerEntries.isEmpty else { return .invalid }

        func locateUsage(in viewer: [String: Any]) -> (nested: Bool, present: Bool, value: Any?) {
            if let limits = viewer["if_can_see_usage_limits"] as? [String: Any],
               let rpcs = limits["rpcs"] as? [String: Any],
               rpcs.keys.contains("getUsageInfo")
            {
                return (true, true, rpcs["getUsageInfo"])
            }
            if let rpcs = viewer["rpcs"] as? [String: Any],
               rpcs.keys.contains("getUsageInfo")
            {
                return (false, true, rpcs["getUsageInfo"])
            }
            return (false, false, nil)
        }

        func isDeniedNullLimits(_ entry: [String: Any]) -> Bool {
            guard let dataDict = entry["data"] as? [String: Any],
                  let viewer = dataDict["viewer"] as? [String: Any],
                  viewer.keys.contains("if_can_see_usage_limits"),
                  viewer["if_can_see_usage_limits"] is NSNull
            else { return false }
            let errors = (entry["errors"] as? [[String: Any]]) ?? []
            let matching = errors.filter { err in
                guard let path = err["path"] as? [String], path.count >= 2 else { return false }
                return path[0] == "viewer" && path[1] == "if_can_see_usage_limits"
            }
            guard !matching.isEmpty else { return false }
            return matching.allSatisfy { err in
                let ext = err["extensions"] as? [String: Any]
                let status = ext?["status"] as? [String: Any]
                let code = status?["code"] as? Int
                return code == 7 || code == 16
            }
        }

        let chosen = viewerEntries.first(where: { entry in
            guard let viewer = (entry["data"] as? [String: Any])?["viewer"] as? [String: Any] else { return false }
            return locateUsage(in: viewer).present
        }) ?? viewerEntries.first(where: { isDeniedNullLimits($0) }) ?? viewerEntries[0]

        guard let dataDict = chosen["data"] as? [String: Any] else { return .invalid }
        if dataDict["viewer"] is NSNull { return .authExpired }
        guard let viewer = dataDict["viewer"] as? [String: Any] else { return .invalid }

        let located = locateUsage(in: viewer)
        if !located.present {
            return isDeniedNullLimits(chosen) ? .deniedAccount : .invalid
        }
        if located.value is NSNull || located.value == nil {
            let errors = (chosen["errors"] as? [[String: Any]]) ?? []
            let expectedPath = located.nested
                ? ["viewer", "if_can_see_usage_limits", "rpcs", "getUsageInfo"]
                : ["viewer", "rpcs", "getUsageInfo"]
            let matching = errors.filter { ($0["path"] as? [String]) == expectedPath }
            let denied = !matching.isEmpty && matching.allSatisfy { err in
                let ext = err["extensions"] as? [String: Any]
                let status = ext?["status"] as? [String: Any]
                let code = status?["code"] as? Int
                return code == 7 || code == 16
            }
            return denied ? .deniedAccount : .invalid
        }

        guard let usageDict = located.value as? [String: Any],
              let pools = usageDict["pools"] as? [[String: Any]]
        else { return .invalid }

        func parseReset(_ raw: String?) -> Date? {
            guard let raw, raw.count >= 10 else { return nil }
            if let d = try? Date(raw, strategy: .iso8601) { return d }
            if let d = try? Date(raw, strategy: .iso8601.time(includingFractionalSeconds: true)) { return d }
            return nil
        }

        func buildWindow(_ key: String, _ minutes: Int) -> RateWindow? {
            guard let pool = pools.first(where: { ($0["poolType"] as? String) == key }),
                  let number = pool["percentageUsed"] as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID()
            else { return nil }
            let fraction = number.doubleValue
            guard fraction.isFinite, fraction >= 0 else { return nil }
            let usedPercent = min(100.0, fraction * 100.0)
            let gxu = pool["gxu"] as? [String: Any]
            let reset = parseReset(gxu?["windowRefreshesAt"] as? String)
            return RateWindow(usedPercent: usedPercent, windowMinutes: minutes, resetsAt: reset, resetDescription: nil)
        }

        let primary = buildWindow("GXU_FIVE_HOURLY", 300)
        let secondary = buildWindow("GXU_WEEKLY", 10080)
        guard primary != nil || secondary != nil else { return .noWindows }
        return .success(OrbSample(
            provider: .gemini,
            source: GeminiProviderDescriptor.webSourceLabel,
            snapshot: .init(primary: primary, secondary: secondary, updatedAt: now)))
    }

    static func mergeSetCookies(existing: String, response: HTTPURLResponse) -> String? {
        guard let url = response.url,
              let headers = response.allHeaderFields as? [String: String]
        else { return nil }
        let incoming = HTTPCookie.cookies(withResponseHeaderFields: headers, for: url)
        guard !incoming.isEmpty else { return nil }

        var order: [String] = []
        var map: [String: String] = [:]
        for part in existing.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let name = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            let value = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            if map[name] == nil { order.append(name) }
            map[name] = value
        }

        var changed = false
        for cookie in incoming {
            if cookie.value.isEmpty || (cookie.expiresDate.map { $0 <= Date() } ?? false) {
                continue
            }
            if map[cookie.name] != cookie.value {
                if map[cookie.name] == nil { order.append(cookie.name) }
                map[cookie.name] = cookie.value
                changed = true
            }
        }
        guard changed else { return nil }
        return order.compactMap { name in map[name].map { "\(name)=\($0)" } }.joined(separator: "; ")
    }

    // Decode only the source the user selected. Never fall through to a different account or CLI.
    static func parse(_ p: UsageProvider, data: Data, at now: Date) throws -> OrbSample {
        let decoder = JSONDecoder()
        typealias Row = WidgetSnapshot.WidgetUsageRowSnapshot
        func row(_ id: String, _ name: String, _ window: RateWindow) -> Row {
            Row(id: id, title: name, percentLeft: window.remainingPercent, window: window)
        }
        switch p {
        case .deepseek:
            let response = try decoder.decode(DeepSeekBalanceResponse.self, from: data)
            let balances = response.balanceInfos
            let cny = balances.filter { $0.currency.uppercased() == "CNY" }
            guard let b = cny.count == 1 ? cny.first : (balances.count == 1 ? balances.first : nil),
                  let amount = Double(b.totalBalance),
                  let wallet = DeepSeekWallet(amount: amount, currency: b.currency, available: response.isAvailable)
            else { throw OrbFetchError.parseError }
            return OrbSample(provider: p, source: "api", snapshot: .init(primary: nil, secondary: nil,
                deepSeekWallet: wallet, updatedAt: now))
        case .codex:
            let response = try decoder.decode(CodexUsageResponse.self, from: data)
            let rows = [response.rateLimit?.primaryWindow, response.rateLimit?.secondaryWindow]
                .enumerated().compactMap { i, item -> Row? in
                    guard let w = item, (0...100).contains(w.usedPercent), w.limitWindowSeconds > 0 else { return nil }
                    let minutes = w.limitWindowSeconds / 60
                    let label: String
                    if minutes == 300 { label = "5 小时" }
                    else if minutes == 10080 { label = "每周" }
                    else if minutes >= 60, minutes % 60 == 0 { label = "\(minutes / 60) 小时" }
                    else { label = "\(minutes) 分钟" }
                    return row(i == 0 ? "session" : "weekly", label,
                        RateWindow(usedPercent: Double(w.usedPercent), windowMinutes: minutes,
                                   resetsAt: Date(timeIntervalSince1970: Double(w.resetAt)), resetDescription: nil))
                }
            guard !rows.isEmpty else { throw OrbFetchError.noUsageWindows }
            return OrbSample(provider: p, source: "oauth", snapshot: .init(primary: rows.first?.window,
                secondary: rows.dropFirst().first?.window, updatedAt: now), rows: rows)
        case .antigravity:
            return try OrbStatusLine.parse(data, now: now)
        case .gemini:
            switch Self.parseGeminiOutcome(data, at: now) {
            case .success(let sample): return sample
            case .authExpired: throw OrbFetchError.authExpired(200)
            case .deniedAccount: throw OrbFetchError.authExpired(403)
            case .noWindows: throw OrbFetchError.noUsageWindows
            case .invalid: throw OrbFetchError.parseError
            }
        default: throw Failure.unavailable
        }
    }
}

private final class OrbTransport: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
            ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}

extension OrbSource {
    static func request(_ p: UsageProvider, token: String, account: String? = nil, geminiPrefix: String = "") throws -> URLRequest {
        let cleaned = p == .gemini ? Self.normalizeGeminiCookie(token) : token
        guard !cleaned.isEmpty, cleaned.utf8.allSatisfy({ (32...126).contains($0) }),
              account?.utf8.allSatisfy({ (33...126).contains($0) }) != false
        else { throw p == .gemini ? OrbFetchError.invalidCookieFormat : Failure.unavailable }
        let url: URL
        switch p {
        case .codex: url = URL(string: "https://chatgpt.com/backend-api/wham/usage")!
        case .deepseek: url = URL(string: "https://api.deepseek.com/user/balance")!
        case .gemini:
            guard cleaned.contains("=") else { throw OrbFetchError.invalidCookieFormat }
            url = Self.geminiURL(prefix: geminiPrefix)
        default: throw Failure.unavailable
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        if p == .gemini {
            request.setValue(cleaned, forHTTPHeaderField: "Cookie")
            request.setValue("https://gemini.google.com/usage", forHTTPHeaderField: "Referer")
            request.setValue("*/*", forHTTPHeaderField: "Accept")
        } else {
            request.setValue("Bearer " + cleaned, forHTTPHeaderField: "Authorization")
            if p == .codex, let account { request.setValue(account, forHTTPHeaderField: "ChatGPT-Account-Id") }
        }
        return request
    }

    enum SnapshotIssue: Error, Equatable {
        case missing, denied, unsafe, invalid, unreadable
        static func openFailure(_ code: Int32) -> Self {
            switch code {
            case ENOENT: .missing
            case EPERM, EACCES: .denied
            case ELOOP, ENOTDIR: .unsafe
            default: .unreadable
            }
        }
        var message: (status: String, detail: String) {
            switch self {
            case .missing: ("未找到快照", "尚未找到 agy 配额快照。仅打开桌面版不能保证生成快照。请在 CLI 回调写入后手动刷新。")
            case .denied: ("权限不足", "无法访问快照。请确认当前用户有读取权限。")
            case .unsafe: ("路径受限", "只接受当前用户私有的普通快照文件，不接受链接。")
            case .invalid: ("快照无效", "需要两组各自的 5 小时与每周剩余比例。缺项、重复或格式异常时不可用。")
            case .unreadable: ("读取失败", "无法读取本地快照，请稍后手动刷新。")
            }
        }
    }

    static func readLocal(_ url: URL, privateSnapshot: Bool = false) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw SnapshotIssue.openFailure(errno) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw SnapshotIssue.unreadable }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid() else { throw SnapshotIssue.unsafe }
        if privateSnapshot, info.st_nlink != 1 || info.st_mode & 0o077 != 0 { throw SnapshotIssue.unsafe }
        guard (1...1048576).contains(info.st_size), let data = try file.read(upToCount: 1048577),
              data.count == info.st_size else { throw SnapshotIssue.invalid }
        return data
    }

    static func statusLine(at url: URL) throws -> OrbSample {
        let data = try readLocal(url, privateSnapshot: true)
        do { return try parse(.antigravity, data: data, at: Date()) }
        catch { throw SnapshotIssue.invalid }
    }

    private static func makeEphemeralSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        return URLSession(configuration: config, delegate: OrbTransport(), delegateQueue: nil)
    }

    #if os(macOS)
    private static func loadChromeGeminiCookieHeaders() throws -> [String] {
        let chromeDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Google/Chrome", isDirectory: true)
        if FileManager.default.fileExists(atPath: chromeDir.path) {
            do {
                _ = try FileManager.default.contentsOfDirectory(atPath: chromeDir.path)
            } catch let err as NSError {
                let isPermissionDenied =
                    (err.domain == NSCocoaErrorDomain && err.code == NSFileReadNoPermissionError)
                    || (err.domain == NSPOSIXErrorDomain && (err.code == Int(EPERM) || err.code == Int(EACCES)))
                if isPermissionDenied {
                    throw OrbFetchError.chromeDiskAccessDenied
                }
            }
        }

        let client = BrowserCookieClient()
        let query = BrowserCookieQuery(domains: ["gemini.google.com", "google.com"], domainMatch: .exact)
        // Call SweetCookieKit directly after explicit user opt-in (bypassing CodexBarCore's background gate).
        let sources: [BrowserCookieStoreRecords]
        do {
            sources = try client.records(matching: query, in: .chrome)
        } catch let err as BrowserCookieError {
            switch err {
            case .accessDenied:
                throw OrbFetchError.chromeKeychainDenied
            default:
                throw OrbFetchError.chromeCookiesUnavailable
            }
        } catch {
            let desc = error.localizedDescription.lowercased()
            if desc.contains("keychain") || desc.contains("denied") || desc.contains("cancel") || desc.contains("auth") {
                throw OrbFetchError.chromeKeychainDenied
            }
            throw OrbFetchError.chromeCookiesUnavailable
        }

        let now = Date()
        var headers: [String] = []
        for storeRecords in sources {
            let matching = storeRecords.records.filter { record in
                if let exp = record.expires, exp <= now { return false }
                let path = record.path.isEmpty ? "/" : record.path
                guard path == "/" || "/usage".hasPrefix(path) || "/_/BardChatUi".hasPrefix(path) else { return false }
                let host = record.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                if host == "gemini.google.com" { return true }
                if host == "google.com" {
                    return record.domain.hasPrefix(".") || record.scope == .domain
                }
                return false
            }
            guard !matching.isEmpty else { continue }
            var byName: [String: BrowserCookieRecord] = [:]
            var order: [String] = []
            for record in matching {
                guard !record.name.isEmpty, !record.value.isEmpty else { continue }
                if let existing = byName[record.name] {
                    let existingHost = existing.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                    let newHost = record.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                    if newHost.count > existingHost.count || (newHost == existingHost && record.path.count > existing.path.count) {
                        byName[record.name] = record
                    }
                } else {
                    byName[record.name] = record
                    order.append(record.name)
                }
            }
            // Prefer profiles that carry Google session cookies.
            let hasAuth = byName.keys.contains(where: {
                $0 == "__Secure-1PSID" || $0 == "__Secure-3PSID" || $0 == "SID" || $0 == "SAPISID"
            })
            guard hasAuth else { continue }
            let header = order.compactMap { name in byName[name].map { "\(name)=\($0.value)" } }.joined(separator: "; ")
            if !header.isEmpty, !headers.contains(header) {
                headers.append(header)
            }
        }
        return headers
    }
    #endif

    private static let rotateLock = NSLock()
    private static nonisolated(unsafe) var lastProactiveRotateAt: Date = .distantPast

    private static func shouldProactivelyRotate(now: Date = Date()) -> Bool {
        Self.rotateLock.lock()
        defer { Self.rotateLock.unlock() }
        guard now.timeIntervalSince(Self.lastProactiveRotateAt) >= 20 * 60 else { return false }
        Self.lastProactiveRotateAt = now
        return true
    }

    private static func rotateGoogleCookies(_ existingCookie: String) async -> String? {
        guard let url = URL(string: "https://accounts.google.com/RotateCookies") else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.httpShouldHandleCookies = false
        req.setValue(existingCookie, forHTTPHeaderField: "Cookie")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("https://accounts.google.com", forHTTPHeaderField: "Origin")
        req.setValue("https://accounts.google.com/", forHTTPHeaderField: "Referer")
        req.setValue("1", forHTTPHeaderField: "X-Same-Domain")
        req.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/135.0.0.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent")
        req.httpBody = Data(#"[000,"-0000000000000000000"]"#.utf8)

        let session = Self.makeEphemeralSession()
        defer { session.invalidateAndCancel() }
        guard let (_, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode)
        else { return nil }
        return Self.mergeSetCookies(existing: existingCookie, response: http)
    }

    private static func fetchGeminiWithCookieOnce(_ rawCookie: String, persistRotation: Bool) async throws -> (sample: OrbSample, finalCookie: String) {
        let normalized = Self.normalizeGeminiCookie(rawCookie)
        guard !normalized.isEmpty, normalized.contains("="), normalized.utf8.allSatisfy({ (32...126).contains($0) }) else {
            throw OrbFetchError.invalidCookieFormat
        }
        let session = Self.makeEphemeralSession()
        defer { session.invalidateAndCancel() }

        let prefixes = ["", "/u/1", "/u/2", "/u/3"]
        var currentCookie = normalized
        var lastError: OrbFetchError = .authExpired(401)

        for prefix in prefixes {
            try Task.checkCancellation()
            let req = try Self.request(.gemini, token: currentCookie, geminiPrefix: prefix)
            let bytes: Data
            let response: URLResponse
            do {
                (bytes, response) = try await session.data(for: req)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw OrbFetchError.networkError
            }
            guard let http = response as? HTTPURLResponse else { throw OrbFetchError.networkError }

            if persistRotation, let merged = Self.mergeSetCookies(existing: currentCookie, response: http) {
                currentCookie = merged
            }

            let status = http.statusCode
            if [301, 302, 303, 307, 308].contains(status) {
                let location = (http.value(forHTTPHeaderField: "Location") ?? "").lowercased()
                if location.contains("google.com/sorry") {
                    throw OrbFetchError.verificationRequired
                }
                throw OrbFetchError.authExpired(status)
            }
            if status == 401 || status == 403 {
                throw OrbFetchError.authExpired(status)
            }
            if status == 429 {
                throw OrbFetchError.rateLimited
            }
            if status >= 500 {
                throw OrbFetchError.serverError(status)
            }
            guard status == 200 else {
                throw OrbFetchError.serverError(status)
            }

            switch Self.parseGeminiOutcome(bytes, at: Date()) {
            case .success(var sample):
                if persistRotation, currentCookie != normalized {
                    sample.updatedSecret = currentCookie
                }
                return (sample, currentCookie)
            case .deniedAccount:
                lastError = .authExpired(403)
                continue
            case .noWindows:
                lastError = .noUsageWindows
                continue
            case .authExpired:
                throw OrbFetchError.authExpired(200)
            case .invalid:
                throw OrbFetchError.parseError
            }
        }
        throw lastError
    }

    private static func fetchGeminiWithCookie(
        _ rawCookie: String,
        persistRotation: Bool,
        allowRotateFallback: Bool = true) async throws -> (sample: OrbSample, finalCookie: String)
    {
        do {
            var outcome = try await Self.fetchGeminiWithCookieOnce(rawCookie, persistRotation: persistRotation)
            if persistRotation, Self.shouldProactivelyRotate() {
                if let rotated = await Self.rotateGoogleCookies(outcome.finalCookie), rotated != outcome.finalCookie {
                    outcome.finalCookie = rotated
                    outcome.sample.updatedSecret = rotated
                }
            }
            return outcome
        } catch let err as OrbFetchError {
            guard allowRotateFallback, case .authExpired = err else { throw err }
            let normalized = Self.normalizeGeminiCookie(rawCookie)
            guard let rotated = await Self.rotateGoogleCookies(normalized), rotated != normalized else {
                throw err
            }
            var (sample, finalCookie) = try await Self.fetchGeminiWithCookieOnce(rotated, persistRotation: true)
            if persistRotation {
                sample.updatedSecret = finalCookie
            }
            return (sample, finalCookie)
        }
    }

    static func fetchGeminiWithCookieForWebSession(_ rawCookie: String) async throws -> (sample: OrbSample, incomingCookies: [HTTPCookie]) {
        let normalized = Self.normalizeGeminiCookie(rawCookie)
        guard !normalized.isEmpty, normalized.contains("="), normalized.utf8.allSatisfy({ (32...126).contains($0) }) else {
            throw OrbFetchError.invalidCookieFormat
        }
        let session = Self.makeEphemeralSession()
        defer { session.invalidateAndCancel() }

        let prefixes = ["", "/u/1", "/u/2", "/u/3"]
        var currentCookie = normalized
        var collectedCookies: [HTTPCookie] = []
        var lastError: OrbFetchError = .authExpired(401)

        for prefix in prefixes {
            try Task.checkCancellation()
            let req = try Self.request(.gemini, token: currentCookie, geminiPrefix: prefix)
            let bytes: Data
            let response: URLResponse
            do {
                (bytes, response) = try await session.data(for: req)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw OrbFetchError.networkError
            }
            guard let http = response as? HTTPURLResponse else { throw OrbFetchError.networkError }

            if let url = http.url, let headers = http.allHeaderFields as? [String: String] {
                let incoming = HTTPCookie.cookies(withResponseHeaderFields: headers, for: url)
                if !incoming.isEmpty {
                    collectedCookies.append(contentsOf: incoming)
                    if let merged = Self.mergeSetCookies(existing: currentCookie, response: http) {
                        currentCookie = merged
                    }
                }
            }

            let status = http.statusCode
            if [301, 302, 303, 307, 308].contains(status) {
                let location = (http.value(forHTTPHeaderField: "Location") ?? "").lowercased()
                if location.contains("google.com/sorry") {
                    throw OrbFetchError.verificationRequired
                }
                throw OrbFetchError.authExpired(status)
            }
            if status == 401 || status == 403 { throw OrbFetchError.authExpired(status) }
            if status == 429 { throw OrbFetchError.rateLimited }
            if status >= 500 { throw OrbFetchError.serverError(status) }
            guard status == 200 else { throw OrbFetchError.serverError(status) }

            switch Self.parseGeminiOutcome(bytes, at: Date()) {
            case .success(let sample):
                return (sample, collectedCookies)
            case .deniedAccount:
                lastError = .authExpired(403)
                continue
            case .noWindows:
                lastError = .noUsageWindows
                continue
            case .authExpired:
                throw OrbFetchError.authExpired(200)
            case .invalid:
                throw OrbFetchError.parseError
            }
        }
        throw lastError
    }

    static func load(_ p: UsageProvider, secret: String) async throws -> OrbSample {
        try Task.checkCancellation()
        func local(_ relative: String) throws -> Data {
            try readLocal(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(relative))
        }
        if p == .antigravity {
            let url = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".codexbar/antigravity/statusline.json")
            return try statusLine(at: url)
        }
        if p == .gemini {
            if secret == Self.webViewSessionSentinel {
                #if os(macOS)
                return try await GeminiWebSession.shared.fetchUsage()
                #else
                throw OrbFetchError.webViewSignInRequired
                #endif
            }
            if secret == Self.chromeSyncSentinel {
                #if os(macOS)
                let (chromeHeaders, cachedHeader): ([String], String?)
                do {
                    chromeHeaders = try await Task.detached(priority: .userInitiated) {
                        try Self.loadChromeGeminiCookieHeaders()
                    }.value
                    cachedHeader = await Task.detached(priority: .utility) {
                        OrbKeychain.load(account: OrbKeychain.geminiChromeCacheAccount)
                    }.value
                } catch let err as OrbFetchError {
                    throw err
                } catch {
                    throw OrbFetchError.chromeCookiesUnavailable
                }

                var candidates = chromeHeaders
                if let cached = cachedHeader, !cached.isEmpty, !candidates.contains(cached) {
                    candidates.append(cached)
                }
                guard !candidates.isEmpty else { throw OrbFetchError.chromeCookiesUnavailable }

                func cacheIfNeeded(_ cookie: String) {
                    guard !cookie.isEmpty, cookie != cachedHeader else { return }
                    Task.detached(priority: .utility) {
                        OrbKeychain.save(cookie, account: OrbKeychain.geminiChromeCacheAccount)
                    }
                }

                var lastError: OrbFetchError = .chromeCookiesUnavailable
                var authExpiredCandidates: [String] = []

                // Pass 1: try fresh Chrome DB headers first, then cached rotated cookie (no RotateCookies yet).
                for header in candidates {
                    try Task.checkCancellation()
                    do {
                        let outcome = try await Self.fetchGeminiWithCookie(
                            header,
                            persistRotation: true,
                            allowRotateFallback: false)
                        cacheIfNeeded(outcome.finalCookie)
                        var sample = outcome.sample
                        sample.updatedSecret = nil
                        return sample
                    } catch let err as OrbFetchError {
                        lastError = err
                        if err == .verificationRequired || err == .rateLimited || err == .networkError {
                            throw err
                        }
                        if case .authExpired = err {
                            authExpiredCandidates.append(header)
                        }
                    }
                }

                // Pass 2: if all candidates returned authExpired (e.g. Chrome closed overnight), attempt Google RotateCookies.
                for header in authExpiredCandidates {
                    try Task.checkCancellation()
                    guard let rotated = await Self.rotateGoogleCookies(header), rotated != header else { continue }
                    do {
                        let outcome = try await Self.fetchGeminiWithCookieOnce(rotated, persistRotation: true)
                        cacheIfNeeded(outcome.finalCookie)
                        var sample = outcome.sample
                        sample.updatedSecret = nil
                        return sample
                    } catch let err as OrbFetchError {
                        lastError = err
                        if err == .verificationRequired || err == .rateLimited || err == .networkError {
                            throw err
                        }
                    }
                }
                throw lastError
                #else
                throw OrbFetchError.chromeCookiesUnavailable
                #endif
            }
            return try await Self.fetchGeminiWithCookie(secret, persistRotation: true, allowRotateFallback: true).sample
        }

        let req: URLRequest
        if p == .codex {
            struct Auth: Decodable {
                struct Tokens: Decodable { let access_token: String; let account_id: String? }
                let tokens: Tokens
            }
            let auth = try JSONDecoder().decode(Auth.self, from: local(".codex/auth.json"))
            req = try request(p, token: auth.tokens.access_token, account: auth.tokens.account_id)
        } else {
            req = try request(p, token: secret)
        }
        try Task.checkCancellation()
        let session = Self.makeEphemeralSession()
        defer { session.invalidateAndCancel() }
        try Task.checkCancellation()
        let bytes: Data
        let response: URLResponse
        do {
            (bytes, response) = try await session.data(for: req)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw OrbFetchError.networkError
        }
        guard let http = response as? HTTPURLResponse else { throw OrbFetchError.networkError }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw OrbFetchError.authExpired(http.statusCode)
        }
        if http.statusCode == 429 { throw OrbFetchError.rateLimited }
        if http.statusCode >= 500 { throw OrbFetchError.serverError(http.statusCode) }
        guard http.statusCode == 200 else { throw OrbFetchError.serverError(http.statusCode) }
        return try parse(p, data: bytes, at: Date())
    }
}

/// Private owner-only (0600) local credential store under ~/Library/Application Support/CodexBarFourOrbs/.
/// Completely avoids macOS Legacy Login Keychain password prompt loops on ad-hoc signed builds.
enum OrbKeychain {
    static let geminiChromeCacheAccount = "gemini-chrome-cache"
    private static let lock = NSLock()

    private static var storeDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("CodexBarFourOrbs", isDirectory: true)
    }

    private static var storeFileURL: URL {
        storeDirectory.appendingPathComponent("credentials.json")
    }

    private static func readStoreUnlocked() -> [String: String] {
        guard let data = try? Data(contentsOf: storeFileURL),
              let dict = try? JSONDecoder().decode([String: String].self, from: data)
        else { return [:] }
        return dict
    }

    private static func writeStoreUnlocked(_ dict: [String: String]) {
        let fm = FileManager.default
        let dir = storeDirectory
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } else {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        }
        guard let data = try? JSONEncoder().encode(dict) else { return }
        let fileURL = storeFileURL
        try? data.write(to: fileURL, options: [.atomic])
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    static func save(_ value: String, for provider: UsageProvider) {
        save(value, account: provider.rawValue)
    }

    static func load(_ provider: UsageProvider) -> String? {
        load(account: provider.rawValue)
    }

    static func delete(_ provider: UsageProvider) {
        delete(account: provider.rawValue)
    }

    static func save(_ value: String, account: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.lock()
        defer { lock.unlock() }
        var dict = readStoreUnlocked()
        if trimmed.isEmpty {
            dict.removeValue(forKey: account)
        } else {
            dict[account] = trimmed
        }
        writeStoreUnlocked(dict)
    }

    static func load(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        let dict = readStoreUnlocked()
        guard let value = dict[account], !value.isEmpty else { return nil }
        return value
    }

    static func delete(account: String) {
        lock.lock()
        defer { lock.unlock() }
        var dict = readStoreUnlocked()
        if dict.removeValue(forKey: account) != nil {
            writeStoreUnlocked(dict)
        }
    }
}
