import AppKit
import CodexBarCore

@MainActor final class OrbConnections {
    typealias Loader = @Sendable (UsageProvider, String) async throws -> OrbSample
    private let load: Loader
    private var cockpitRead: OrbCockpitClient.Read?
    private var cockpitValue: OrbCockpit.Result?
    private var cockpitIssue: OrbCockpit.Issue?
    #if COCKPIT_ONCE
    private(set) var onceSpent = false
    // Called only after the user accepts the single-attempt prompt.
    func beginVerification(_ attempt: OrbCockpitOnce) {
        guard !onceSpent, !enabled.contains(.antigravity) else { return }
        onceSpent = true
        startCockpit(simulated:false) { try await attempt.perform() }
    }
    #elseif !COCKPIT_REVIEW
    // A separate host integration would have to provide independently
    // authenticated session access after explicit user approval per read.
    var approveLocalRead: (@MainActor @Sendable () async -> OrbCockpitClient.Grant?)?
    #endif
    private(set) var cockpitSimulated = false
    var cockpitActive: Bool { cockpitRead != nil }
    private var automatic: OrbAutomaticQuota?
    typealias AXReader = @Sendable () async throws -> OrbAXQuota
    private var axReader: AXReader?
    typealias PageReader = @MainActor (TimeInterval) -> AXReader
    private var pageReader: PageReader?
    private var permissionCheck: (@Sendable () -> Bool)?
    private var manualPage = false
    var canOpenModels: Bool { pageReader != nil }
    private var axResult: Result<OrbAXQuota,OrbAXError>?
    private var nextAXRead: Date?
    var automaticStatus: String? {
        #if COCKPIT_ONCE
        if onceSpent { return pending.contains(.antigravity) ? "单次验证中 · 关闭开关可取消" : "验证已结束 · 关闭开关清空结果" }
        #endif
        if cockpitActive { return cockpitSimulated ? "合成测试 · 非真实额度 · 无连接" : "本地服务 · 仅手动查询" }
        if manualPage { return "Antigravity · 手动页面读取 · 可能是缓存" }
        if axReader != nil { return "桌面直读 · 每分钟检查模型页" }
        guard let automatic else { return nil }
        return automatic.failure == nil ? "Antigravity · 每 5 分钟刷新" : "Antigravity · 正在重试"
    }
    private var desktop: DesktopQuota?
    private var importing = false
    private var secrets: [UsageProvider:String] = [:]
    private var jobs: [UsageProvider:Task<Void,Never>] = [:]
    private var samples: [UsageProvider:OrbSample] = [:]
    private var failed: [UsageProvider:OrbFetchError] = [:]
    private var lastFetchAttempt: [UsageProvider:Date] = [:]
    private let defaults = UserDefaults.standard
    private static let geminiModeKey = "fourOrbs.gemini.mode"
    private static let refreshIntervalKey = "fourOrbs.refreshIntervalSeconds"
    private(set) var refreshInterval: TimeInterval
    var changed: (() -> Void)?
    var enabled: Set<UsageProvider> { Set(secrets.keys).union(cockpitActive || axReader != nil || automatic != nil || desktop != nil || importing ? [.antigravity] : []) }
    var pending: Set<UsageProvider> { Set(jobs.keys) }
    var isGeminiWebViewSession: Bool { secrets[.gemini] == OrbSource.webViewSessionSentinel }
    var isGeminiChromeSync: Bool { secrets[.gemini] == OrbSource.chromeSyncSentinel }
    func needsFullDiskAccess(_ p: UsageProvider) -> Bool {
        p == .gemini && isGeminiChromeSync && failed[.gemini] == .chromeDiskAccessDenied
    }
    func needsWebViewLogin(_ p: UsageProvider) -> Bool {
        guard p == .gemini else { return false }
        if !enabled.contains(.gemini) { return false }
        guard let err = failed[.gemini] else { return false }
        switch err {
        case .webViewSignInRequired, .verificationRequired:
            return true
        case .authExpired:
            // Offer 1-click switch to the built-in persistent WebKit session whenever manual/Chrome cookie expires.
            return true
        default:
            return false
        }
    }
    func needsChromeGeminiPage(_ p: UsageProvider) -> Bool {
        guard p == .gemini, isGeminiChromeSync, let err = failed[.gemini] else { return false }
        switch err {
        case .authExpired, .verificationRequired, .chromeCookiesUnavailable:
            return true
        default:
            return false
        }
    }
    var shouldAutoRefreshGeminiOnChromeActivity: Bool {
        isGeminiChromeSync && (samples[.gemini] == nil || failed[.gemini] != nil)
    }

    init(load: @escaping Loader = OrbSource.load) {
        self.load = load
        let saved = UserDefaults.standard.double(forKey: Self.refreshIntervalKey)
        self.refreshInterval = saved >= 15 ? saved : 60
    }

    func setRefreshInterval(_ seconds: TimeInterval) {
        let clamped = max(15, seconds)
        self.refreshInterval = clamped
        self.defaults.set(clamped, forKey: Self.refreshIntervalKey)
        self.automatic?.updateInterval(clamped)
        self.tick()
        self.changed?()
    }

    func refreshIfOlderThan(_ minAge: TimeInterval, provider: UsageProvider? = nil, now: Date = Date()) {
        let targets: [UsageProvider] = if let provider { [provider] } else { UsageOrbReading.order }
        for p in targets where enabled.contains(p) && jobs[p] == nil {
            let lastAttempt = lastFetchAttempt[p] ?? samples[p]?.snapshot.updatedAt ?? .distantPast
            if now.timeIntervalSince(lastAttempt) >= minAge {
                refresh(p)
            }
        }
    }

    private func prefKey(_ p: UsageProvider) -> String { "fourOrbs.enabled.\(p.rawValue)" }

    private func isPreferredEnabled(_ p: UsageProvider, defaultValue: Bool) -> Bool {
        if defaults.object(forKey: prefKey(p)) == nil { return defaultValue }
        return defaults.bool(forKey: prefKey(p))
    }

    private func setPreferredEnabled(_ p: UsageProvider, _ value: Bool) {
        defaults.set(value, forKey: prefKey(p))
    }

    func restoreSavedConnections() {
        #if !COCKPIT_REVIEW && !COCKPIT_ONCE
        if isPreferredEnabled(.antigravity, defaultValue: true), !enabled.contains(.antigravity) {
            startAutomatic(OrbAutomaticQuota(query: AntigravityOrbCLI.fetch, now: Date.init, interval: self.refreshInterval))
        }
        let codexAuth = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/auth.json")
        if isPreferredEnabled(.codex, defaultValue: FileManager.default.fileExists(atPath: codexAuth.path)),
           !enabled.contains(.codex)
        {
            authorize(.codex, value: "")
        }
        if isPreferredEnabled(.gemini, defaultValue: true), !enabled.contains(.gemini) {
            let mode = defaults.string(forKey: Self.geminiModeKey)
            if mode == "webview" {
                authorize(.gemini, value: OrbSource.webViewSessionSentinel)
            } else if mode == "chrome" {
                authorize(.gemini, value: OrbSource.chromeSyncSentinel)
            } else {
                Task { @MainActor [weak self] in
                    let saved = await Task.detached(priority: .utility) { OrbKeychain.load(.gemini) }.value
                    guard let self, let saved, !self.enabled.contains(.gemini) else { return }
                    self.authorize(.gemini, value: saved)
                }
            }
        }
        if isPreferredEnabled(.deepseek, defaultValue: true), !enabled.contains(.deepseek) {
            Task { @MainActor [weak self] in
                let saved = await Task.detached(priority: .utility) { OrbKeychain.load(.deepseek) }.value
                guard let self, let saved, !self.enabled.contains(.deepseek) else { return }
                self.authorize(.deepseek, value: saved)
            }
        }
        #endif
    }

    func refreshAll() {
        for p in UsageOrbReading.order where enabled.contains(p) {
            refresh(p)
        }
    }

    func refreshOnWake() {
        // Cancel any pre-sleep Antigravity CLI subprocess that may have been suspended across display sleep.
        if automatic != nil {
            jobs.removeValue(forKey: .antigravity)?.cancel()
        }
        refreshAll()
    }

    func retryTransientFailures() {
        if let automatic, automatic.failure != nil, jobs[.antigravity] == nil {
            refresh(.antigravity)
        } else if automatic != nil, samples[.antigravity] == nil, jobs[.antigravity] == nil {
            refresh(.antigravity)
        }
        for (p, err) in failed where err.isTransient && enabled.contains(p) {
            refresh(p)
        }
    }

    func rows(at date: Date = Date()) -> [UsageOrbReading] {
        OrbExamples.rows(false).map { empty in
            let p = empty.provider
            guard enabled.contains(p) else { return empty }
            if p == .antigravity, cockpitActive {
                if let cockpitValue { return cockpitValue.reading(at:date, simulated:cockpitSimulated) }
                var r = UsageOrbReading(provider:p, source:OrbCockpit.title(cockpitSimulated), timestamp:nil)
                r.status = cockpitIssue == nil ? "读取中" : "不可用"
                if let cockpitIssue { r.notes = [cockpitIssue.message, "旧读数已清空。未切换到其他来源。"] }
                return r
            }
            if p == .antigravity, axReader != nil {
                if permissionCheck?() == false { axResult = .failure(.permission) }
                if case let .success(quota) = axResult { return quota.reading(at:date) }
                var unavailable = UsageOrbReading(provider:p,source:"Antigravity · 桌面直读",timestamp:nil)
                unavailable.status = "读取中"
                if manualPage {
                    unavailable.notes = ["可能临时切换到 Antigravity。请暂停操作，操作时将停止。"]
                }
                if case let .failure(issue) = axResult {
                    unavailable.status = "不可用"
                    unavailable.notes = [issue.hint, "可手动打开模型页再点「重新读取模型页」，无需切换应用。"]
                }
                return unavailable
            }
            if p == .antigravity, let automatic {
                return automatic.reading(samples[p], at: date, pending: jobs[p] != nil)
            }
            if p == .antigravity, importing {
                var progress = UsageOrbReading(provider:p, source:"Antigravity · 桌面截图", timestamp:nil)
                progress.status = "识别中…"
                progress.notes = ["正在本机识别，首次处理可能需要数秒。断开可取消导入。"]
                return progress
            }
            if p == .antigravity, let desktop { return desktop.reading(at:date) }
            if let sample = samples[p] {
                var r = sample.reading(at: date)
                if p == .gemini, (isGeminiWebViewSession || isGeminiChromeSync) {
                    r = UsageOrbReading(
                        provider: r.provider,
                        source: isGeminiWebViewSession ? "内置独立会话" : "Chrome 自动同步",
                        timestamp: r.timestamp,
                        percent: r.percent,
                        walletLine: r.walletLine,
                        status: r.status,
                        windows: r.windows,
                        notes: r.notes)
                }
                if let err = failed[p], err.isTransient {
                    r.notes.insert("上次刷新遇网络波动（\(err.message(for: p).status)），暂显示最近有效值并稍后重试。", at: 0)
                }
                return r
            }
            var r = p == .antigravity
                ? UsageOrbReading(provider: p, source: "agy · statusLine", timestamp: nil)
                : (p == .gemini && (isGeminiWebViewSession || isGeminiChromeSync)
                    ? UsageOrbReading(provider: p, source: isGeminiWebViewSession ? "内置独立会话" : "Chrome 自动同步", timestamp: nil)
                    : empty)
            if jobs[p] == nil, let err = failed[p] {
                let msg = err.message(for: p)
                r.status = msg.status
                r.notes = [msg.detail]
            } else {
                r.status = jobs[p] != nil ? "读取中" : "暂无数据"
                r.notes = [OrbSource.notice(p)]
            }
            return r
        }
    }

    func disconnect(_ p: UsageProvider) {
        setPreferredEnabled(p, false)
        if p == .gemini {
            let wasWebView = isGeminiWebViewSession
            defaults.removeObject(forKey: Self.geminiModeKey)
            OrbKeychain.delete(.gemini)
            OrbKeychain.delete(account: OrbKeychain.geminiChromeCacheAccount)
            #if os(macOS)
            if wasWebView {
                Task { await GeminiWebSession.shared.clearSession() }
            }
            #endif
        } else if p == .deepseek {
            OrbKeychain.delete(.deepseek)
        }
        if p == .antigravity {
            cockpitRead = nil
            cockpitValue = nil
            cockpitIssue = nil
            cockpitSimulated = false
            desktop = nil
            importing = false
            automatic = nil
            axReader = nil
            pageReader = nil
            permissionCheck = nil
            manualPage = false
            axResult = nil
            nextAXRead = nil
        }
        secrets[p] = nil
        jobs.removeValue(forKey:p)?.cancel()
        samples[p] = nil
        failed[p] = nil
        lastFetchAttempt[p] = nil
        changed?()
    }

    func acceptDesktop(_ quota: DesktopQuota) {
        guard !cockpitActive, axReader == nil, automatic == nil, secrets[.antigravity] == nil else { return }
        desktop = quota
        changed?()
    }

    private func chooseDesktop() {
        guard !importing, let file = DesktopQuota.chooseFile() else { return }
        startImport { try DesktopQuota.scan(file,now:Date()) }
    }

    func startImport(_ scan: @escaping @Sendable () throws -> DesktopQuota) {
        guard !cockpitActive, axReader == nil, automatic == nil, !importing, secrets[.antigravity] == nil else { return }
        importing = true
        jobs[.antigravity] = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let outcome = await Task.detached(priority:.userInitiated) { Result { try scan() } }.value
            guard !Task.isCancelled, let self, self.importing else { return }
            let confirmed = DesktopQuota.review(outcome)
            guard !Task.isCancelled, self.importing else { return }
            self.importing = false
            self.jobs[.antigravity] = nil
            if let confirmed { self.acceptDesktop(confirmed) } else { self.changed?() }
        }
        changed?()
    }

    func reconfigure(_ p: UsageProvider) {
        guard p == .gemini || p == .deepseek else { return }
        #if !COCKPIT_ONCE && !COCKPIT_REVIEW
        presentCredentialDialog(for: p)
        #endif
    }

    func confirm(_ p: UsageProvider) {
        guard UsageOrbReading.order.contains(p), !enabled.contains(p) else { return }
        #if COCKPIT_ONCE
        let prompt = NSAlert()
        prompt.window.level = .modalPanel
        prompt.messageText = "四球 · Antigravity 单次验证"
        guard p == .antigravity, !onceSpent else {
            prompt.informativeText = p == .antigravity ? OrbCockpit.Issue.spent.message : "验证版只检查 Antigravity，其他服务保持断开。"
            prompt.runModal()
            return
        }
        prompt.informativeText = "只检查正在运行的 Antigravity、签名子进程和本机监听端口。每次启动仅能确认一次。此包缺少独立可信的会话和证书来源，会在联网前停止，不会获取令牌或查询账户。"
        prompt.addButton(withTitle:"取消")
        prompt.addButton(withTitle:"仅检查一次")
        if prompt.runModal() == .alertSecondButtonReturn { beginVerification(.local()) }
        #elseif COCKPIT_REVIEW
        // No provider in this bundle can open a real connection through the panel.
        let prompt = NSAlert()
        prompt.window.level = .modalPanel
        prompt.messageText = "四球 · 本地额度离线审阅"
        guard p == .antigravity else {
            prompt.informativeText = "审阅版不连接真实服务。可用合成演示查看其他三球。"
            prompt.runModal()
            return
        }
        prompt.informativeText = "仅使用内置合成响应。首次显示两组四项，再点「切换合成响应」依次查看单模型、验证失败和缺项。不会访问本机服务或账户。"
        prompt.addButton(withTitle:"取消")
        prompt.addButton(withTitle:"查看合成数据")
        if prompt.runModal() == .alertSecondButtonReturn {
            let demo = OrbCockpitFixtures()
            startCockpit(simulated:true) { try await demo.next() }
        }
        #else
        if p == .antigravity {
            setPreferredEnabled(.antigravity, true)
            startAutomatic(OrbAutomaticQuota(query: AntigravityOrbCLI.fetch, now: Date.init, interval: self.refreshInterval))
            return
        }
        if p == .codex {
            setPreferredEnabled(.codex, true)
            authorize(.codex, value: "")
            return
        }
        presentCredentialDialog(for: p)
        #endif
    }

    func startGeminiWebViewLogin() {
        #if os(macOS) && !COCKPIT_ONCE && !COCKPIT_REVIEW
        GeminiWebSession.shared.presentLoginWindow { [weak self] in
            guard let self else { return }
            self.defaults.set("webview", forKey: Self.geminiModeKey)
            OrbKeychain.delete(.gemini)
            OrbKeychain.delete(account: OrbKeychain.geminiChromeCacheAccount)
            self.setPreferredEnabled(.gemini, true)
            self.replaceSecret(.gemini, value: OrbSource.webViewSessionSentinel)
        }
        #endif
    }

    #if !COCKPIT_ONCE && !COCKPIT_REVIEW
    private func presentCredentialDialog(for p: UsageProvider) {
        let alert = NSAlert()
        alert.window.level = .modalPanel
        if p == .gemini {
            alert.messageText = "连接 Gemini App 聊天额度"
            alert.informativeText = "方式一（强烈推荐 · 永久独立保活）：点击下方「内置窗口登录 Gemini」，像 Safari 一样登录一次 Google 账号。独立会话不受 Chrome 轮换/关闭影响，免全盘权限、零钥匙串弹窗、重启自动保持。\n\n方式二：若不想在内置窗口登录，可在下方粘贴手动 Cookie 值："
            alert.addButton(withTitle: "内置窗口登录 Gemini（推荐）")
            alert.addButton(withTitle: "使用手动 Cookie")
            alert.addButton(withTitle: "取消")
        } else {
            alert.messageText = "连接 DeepSeek API 余额"
            alert.informativeText = OrbSource.notice(p) + "\n\n输入后立即查询，之后自动刷新。"
            alert.addButton(withTitle: "连接并读取")
            alert.addButton(withTitle: "取消")
        }

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 330, height: 56))
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 28, width: 330, height: 26))
        field.placeholderString = p == .gemini ? "备选手动方式：粘贴 Cookie 值" : "DeepSeek API Key（sk-...）"
        let remember = NSButton(checkboxWithTitle: "保存到本机私有配置（重启自动恢复，不弹钥匙串）", target: nil, action: nil)
        remember.frame = NSRect(x: 0, y: 0, width: 330, height: 22)
        remember.state = .on
        container.addSubview(field)
        container.addSubview(remember)
        alert.accessoryView = container
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        defer { field.stringValue = "" }

        let response = alert.runModal()
        if p == .gemini {
            if response == .alertFirstButtonReturn {
                self.startGeminiWebViewLogin()
                return
            }
            guard response == .alertSecondButtonReturn else { return }
            let value = OrbSource.normalizeGeminiCookie(field.stringValue)
            guard !value.isEmpty else { return }
            defaults.set("manual", forKey: Self.geminiModeKey)
            OrbKeychain.delete(account: OrbKeychain.geminiChromeCacheAccount)
            if remember.state == .on {
                OrbKeychain.save(value, for: .gemini)
            } else {
                OrbKeychain.delete(.gemini)
            }
            setPreferredEnabled(.gemini, true)
            replaceSecret(.gemini, value: value)
        } else {
            guard response == .alertFirstButtonReturn else { return }
            let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return }
            if remember.state == .on {
                OrbKeychain.save(value, for: p)
            } else {
                OrbKeychain.delete(p)
            }
            setPreferredEnabled(p, true)
            replaceSecret(p, value: value)
        }
    }

    private func replaceSecret(_ p: UsageProvider, value: String) {
        jobs.removeValue(forKey: p)?.cancel()
        samples[p] = nil
        failed[p] = nil
        secrets[p] = value
        refresh(p)
    }
    #endif

    func startCockpit(simulated: Bool, read: @escaping OrbCockpitClient.Read) {
        guard !enabled.contains(.antigravity) else { return }
        cockpitSimulated = simulated
        cockpitRead = read
        refresh(.antigravity)
    }

    private func readCockpit(_ read: @escaping OrbCockpitClient.Read) {
        guard jobs[.antigravity] == nil else { return }
        #if COCKPIT_ONCE
        if onceSpent && (cockpitValue != nil || cockpitIssue != nil) { return }
        #endif
        cockpitValue = nil
        cockpitIssue = nil
        jobs[.antigravity] = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let outcome: Result<OrbCockpit.Result, OrbCockpit.Issue>
            do {
                let data = try await read()
                try Task.checkCancellation()
                outcome = .success(try OrbCockpit.parse(data, now:Date()))
            } catch { outcome = .failure(error as? OrbCockpit.Issue ?? .transport) }
            guard !Task.isCancelled, let self, self.cockpitActive else { return }
            self.jobs[.antigravity] = nil
            switch outcome {
            case .success(let parsed): self.cockpitValue = parsed
            case .failure(let issue): self.cockpitIssue = issue
            }
            self.changed?()
        }
        changed?()
    }

    func authorize(_ p: UsageProvider, value:String) {
        guard UsageOrbReading.order.contains(p), !enabled.contains(p) else { return }
        secrets[p] = value
        refresh(p)
    }

    func startAutomatic(_ source: OrbAutomaticQuota) {
        guard !enabled.contains(.antigravity) else { return }
        automatic = source
        refresh(.antigravity)
    }

    func startAX(pageReader: PageReader? = nil, permission: (@Sendable () -> Bool)? = nil, reader: @escaping AXReader) {
        guard !enabled.contains(.antigravity) else { return }
        self.pageReader = pageReader
        permissionCheck = permission
        axReader = reader
        refresh(.antigravity)
    }

    func openModelsOnce() {
        guard let pageReader, axReader != nil, jobs[.antigravity] == nil else { return }
        let click = ProcessInfo.processInfo.systemUptime
        readAX(pageReader(click),manual:true)
    }

    private func readAX(_ read: @escaping AXReader, manual:Bool = false) {
        guard jobs[.antigravity] == nil else { return }
        manualPage = manual
        axResult = nil
        nextAXRead = nil
        jobs[.antigravity] = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let outcome: Result<OrbAXQuota,OrbAXError>
            do { outcome = .success(try await read()) }
            catch { outcome = .failure(error as? OrbAXError ?? .incomplete) }
            guard !Task.isCancelled, let self, self.axReader != nil else { return }
            self.jobs[.antigravity] = nil
            self.axResult = outcome
            self.nextAXRead = manual ? nil : Date().addingTimeInterval(60)
            self.changed?()
        }
        changed?()
    }

    func tick(at date: Date = Date()) {
        if let nextAXRead, date >= nextAXRead, axReader != nil {
            refresh(.antigravity)
        }
        if let automatic, jobs[.antigravity] == nil {
            let expiredSample = samples[.antigravity].map {
                date.timeIntervalSince($0.snapshot.updatedAt) >= OrbAutomaticQuota.staleThreshold
            } ?? false
            let isDue = automatic.due.map { automatic.now() >= $0 } ?? true
            if expiredSample || isDue {
                refresh(.antigravity)
            }
        }
        for p in [UsageProvider.gemini, .codex, .deepseek] where secrets[p] != nil && jobs[p] == nil {
            let last = lastFetchAttempt[p] ?? .distantPast
            if date.timeIntervalSince(last) >= self.refreshInterval {
                refresh(p)
            }
        }
    }

    private func queryCLI(_ source: OrbAutomaticQuota) {
        guard jobs[.antigravity] == nil else { return }
        lastFetchAttempt[.antigravity] = Date()
        source.started()
        jobs[.antigravity] = Task { [weak self] in
            guard !Task.isCancelled else { return }
            var sample: OrbSample?
            var failure: AntigravityOrbCLI.Failure?
            do {
                let data = try await source.query()
                try Task.checkCancellation()
                sample = try OrbSample.antigravityCLI(data, at: source.now())
            } catch {
                failure = error as? AntigravityOrbCLI.Failure ?? .queryFailed
            }
            guard !Task.isCancelled, let self, self.automatic === source else { return }
            self.jobs[.antigravity] = nil
            if let sample {
                self.samples[.antigravity] = sample
            } else {
                // Keep a recent non-stale sample across momentary screen-wake/network blips.
                let keepExisting = self.samples[.antigravity].map {
                    source.now().timeIntervalSince($0.snapshot.updatedAt) < OrbAutomaticQuota.staleThreshold
                } ?? false
                if !keepExisting {
                    self.samples[.antigravity] = nil
                }
            }
            source.finished(failure)
            self.changed?()
        }
        changed?()
    }

    func refresh(_ p: UsageProvider) {
        if p == .antigravity, let cockpitRead {
            readCockpit(cockpitRead)
            return
        }
        if p == .antigravity, let axReader {
            readAX(axReader)
            return
        }
        if p == .antigravity, let automatic {
            queryCLI(automatic)
            return
        }
        if p == .antigravity, desktop != nil {
            chooseDesktop()
            return
        }
        guard let value = secrets[p], jobs[p] == nil else { return }
        lastFetchAttempt[p] = Date()
        if p == .antigravity { samples[p] = nil; failed[p] = nil }
        jobs[p] = Task { [weak self, load] in
            guard !Task.isCancelled else { return }
            var fetchError: OrbFetchError = .networkError
            var result: OrbSample?
            do {
                result = try await load(p, value)
            } catch let err as OrbFetchError {
                fetchError = err
            } catch let issue as OrbSource.SnapshotIssue {
                fetchError = .snapshot(issue)
            } catch {
                fetchError = .parseError
            }
            guard !Task.isCancelled, let self, self.enabled.contains(p) else { return }
            self.jobs[p] = nil
            if let result, result.provider == p {
                if let rotated = result.updatedSecret,
                   self.secrets[p] != OrbSource.chromeSyncSentinel,
                   self.secrets[p] != OrbSource.webViewSessionSentinel,
                   rotated != self.secrets[p]
                {
                    self.secrets[p] = rotated
                    if OrbKeychain.load(p) != nil {
                        OrbKeychain.save(rotated, for: p)
                    }
                }
                self.samples[p] = result
                self.failed[p] = nil
            } else {
                // Keep a recent valid reading across momentary wake/network blips; always clear on auth/cookie failure.
                let keepExisting = fetchError.isTransient
                    && (self.samples[p].map { Date().timeIntervalSince($0.snapshot.updatedAt) < 30 * 60 } ?? false)
                if !keepExisting {
                    self.samples[p] = nil
                }
                self.failed[p] = fetchError
            }
            self.changed?()
        }
        changed?()
    }
}
