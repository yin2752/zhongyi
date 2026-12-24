import AppKit
import ApplicationServices
import CodexBarCore

// Narrow read-only seam. Tests supply an in-memory tree and never create a real AX client.
protocol OrbAXNode {
    var role: String { get }
    var children: [Self] { get }
    var isModelPage: Bool { get }
    var otherSettings: Bool { get }
    var label: String { get }
    var quotaChildren: [Self] { get }
}
extension OrbAXNode {
    var otherSettings:Bool { false }
    var quotaChildren: [Self] { children }
}

enum OrbAXError: Error, Equatable {
    case diagnostic(OrbAXDiagnostic), lost(OrbAXDiagnostic)
    case pathCheck(OrbPathReport)
    case pathContext(OrbAXDiagnostic,OrbPathReport)
    indirect case recovery(OrbAXError, OrbAXError?, OrbAXError?)

    static func recoveryFailure(_ result:Result<OrbAXQuota,Error>, cleanup:Error, focus:Bool) -> Self {
        let stage:Self = focus ? .focusRestore : .restore
        var original:Self?
        if case let .failure(error) = result { original = error as? OrbAXError }
        var detail:OrbAXError?
        if let issue = cleanup as? OrbAXError {
            switch issue {
            case .diagnostic, .pathCheck, .pathContext: detail = issue
            default: break
            }
        }
        guard original != nil || detail != nil else { return stage }
        return .recovery(stage,original,detail)
    }
    var stopsActions:Bool {
        switch self {
        case .activity, .permission, .lost: true
        default: false
        }
    }
    case noOpenModel
    case permission, notRunning, page, incomplete, timeout, structure, groups, windows, ambiguous
    case activity, unsafeWindow, restore, noControl, activation, focusRestore, previousWindow
    var hint: String {
        switch self {
        case .recovery(let stage,let original,let detail):
            [stage.hint, original?.hint, detail?.hint].compactMap { $0 }.joined(separator:" ")
        case .pathContext(let code,let report): code.rawValue + "。" + report.summary
        case .pathCheck(let report): report.rejection + "。" + report.summary
        case .diagnostic(let issue): issue.rawValue
        case .lost(let issue): issue.rawValue + "。已停止，请检查原窗口。"
        case .noOpenModel: "没有已打开的模型页。"
        case .activity: "检测到操作或窗口变化，已停止并清空。请按需手动收起设置或返回原应用。"
        case .activation: "F04 · 系统未确认切换到 Antigravity，已清空。请检查前台窗口。"
        case .previousWindow: "无法安全识别原前台窗口，未切换应用。"
        case .focusRestore: "F05 · 无法确认已返回原前台窗口，已清空。请手动检查窗口。"
        case .unsafeWindow: "需要一个未隐藏、未最小化的 Antigravity 普通窗口，请关闭其他设置或对话框。"
        case .noControl: "未能确认唯一的设置控件。请手动打开「设置 → 模型」。"
        case .restore: "R01 · 无法确认已恢复原页面，读数已清空。请检查 Antigravity 窗口。"
        case .permission: "四球没有辅助功能权限。请检查「隐私与安全」中的设备控制和数据访问。"
        case .notRunning: "未找到运行中的 Antigravity 桌面版。"
        case .page: "请在 Antigravity 打开「设置 → 模型」，再点击读取。"
        case .incomplete: "模型组或剩余比例不完整，无法确认额度。请检查模型页。"
        case .structure: "未识别模型配额页标题或布局（AX1）。"
        case .groups: "未识别唯一的 Gemini 和 Claude / GPT 两组模型（AX2）。"
        case .windows: "无法配对每周和 5 小时剩余额度（AX3）。"
        case .ambiguous: "剩余比例缺失或含义不明确（AX4）。"
        case .timeout: "桌面界面暂时无响应，请稍后重试。"
        }
    }
}

struct OrbAXQuota: Sendable {
    enum Group: String, CaseIterable { case gemini = "Gemini", thirdParty = "Claude / GPT" }
    enum Window: String, CaseIterable { case five = "5 小时", week = "每周" }
    enum ReadPath: Sendable { case direct, temporary, foreground }
    var path: ReadPath? = nil
    var pathReport:OrbPathReport? = nil
    let readAt: Date
    let values: [Group: [Window: Double]]

    static func accepts(_ url: URL) -> Bool {
        (try? OrbPage.route(url).page) == .models
    }

    private static func normalized(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.lowercased()
            .filter { !$0.isWhitespace && $0 != "\u{200B}" && $0 != "\u{FEFF}" }
    }

    // Some Chromium controls repeat the same value in the parent name and a child.
    // Require a complete match: "1%" is not a duplicate of "91%".
    static func combined(_ fields: [String]) -> String {
        func includes(_ full: String, _ small: String) -> Bool {
            let a = normalized(full), b = normalized(small)
            if a == b { return true }
            if b.hasSuffix("%"), a.hasSuffix(b) {
                guard let preceding = a.dropLast(b.count).last else { return true }
                return !preceding.isNumber && !".,+-−~<>≈≤≥".contains(preceding)
            }
            return b.contains("剩余") && a.hasPrefix(b) && !b.contains("%")
        }
        var unique: [String] = []
        for field in fields where !field.isEmpty {
            if unique.contains(where:{ includes($0,field) }) { continue }
            unique.removeAll { includes(field,$0) }
            unique.append(field)
        }
        return unique.joined(separator:" ")
    }

    // AX exposes either one combined line or separate caption, countdown and percentage nodes.
    // Split at explicit "remaining" labels, never at the numbers in reset descriptions.
    private static func measurements(_ fragments: [String]) throws -> [Window:Double] {
        let raw = fragments.joined(separator:" ").precomposedStringWithCompatibilityMapping
        guard raw.utf8.count <= 4096,
              raw.range(of:#"[0-9]\s+[0-9]"#,options:.regularExpression) == nil else {
            throw OrbAXError.ambiguous
        }
        let text = normalized(raw)
        let label = try NSRegularExpression(pattern:
            #"每周(?:限额|配额)剩余|5小时(?:限额|配额)剩余|weekly(?:limit|quota)remaining|(?:5|five)-?hour(?:limit|quota)remaining"#)
        let string = text as NSString
        let markers = label.matches(in:text,range:NSRange(location:0,length:string.length))
        guard markers.count == 2, markers[0].range.location == 0 else { throw OrbAXError.windows }
        var values: [Window:Double] = [:]
        for (i,marker) in markers.enumerated() {
            let name = string.substring(with:marker.range)
            let period: Window = name.hasPrefix("每周") || name.hasPrefix("weekly") ? .week : .five
            guard values[period] == nil else { throw OrbAXError.windows }
            let start = NSMaxRange(marker.range)
            let end = i == 0 ? markers[1].range.location : string.length
            let body = string.substring(with:NSRange(location:start,length:end-start))
            let percent = try NSRegularExpression(pattern:#"[0-9]{1,3}(?:\.[0-9]{1,2})?%"#)
            let hits = percent.matches(in:body,range:NSRange(body.startIndex...,in:body))
            guard hits.count == 1, let hit = hits.first,
                  let number = Double((body as NSString).substring(with:hit.range).dropLast()),
                  (0...100).contains(number) else { throw OrbAXError.ambiguous }
            // Only accept the observed reset prose. Removing the matched value must leave no
            // other quantities except explicit time units. A range or an "used" label fails.
            let rest = (body as NSString).replacingCharacters(in:hit.range,with:"")
            let reset = #"^:?(?:您已使用了部分(?:每周|5小时)(?:限额|配额)[。.]?)?(?:(?:它将在以下时间后完全刷新|将在以下时间后完全刷新|重置时间|重置倒计时):?(?:[0-9]{1,3}(?:天|小时|分钟|秒)){1,4}[。.]?)?$"#
            guard rest.range(of:reset,options:.regularExpression) != nil,
                  NSMaxRange(hit.range) == (body as NSString).length || hit.range.location == 0 else {
                throw OrbAXError.ambiguous
            }
            values[period] = number
        }
        return values
    }

    static func read<N: OrbAXNode>(_ windows: [N], now: Date, distinguishMissing: Bool = false) throws -> Self {
        var budget = 420
        var pages: [N] = []
        var otherSettings = false
        let containers: Set<String> = ["AXWindow","AXGroup","AXScrollArea","AXSplitGroup","AXDialog",
            "AXSheet","AXSection","AXList","AXListItem","AXRow","AXCell","AXGenericElement","AXScrollView"]
        let textRoles: Set<String> = ["AXStaticText","AXText","AXProgressIndicator","AXValueIndicator"]
        func check(_ depth: Int) throws {
            try Task.checkCancellation()
            budget -= 1
            guard depth < 20, budget >= 0 else { throw OrbAXError.structure }
        }
        func inspect(_ node: N, _ depth: Int) throws {
            try check(depth)
            let role = node.role
            if role == "AXWebArea" {
                if node.isModelPage { pages.append(node) }
                else if distinguishMissing && node.otherSettings { otherSettings = true }
                return
            }
            guard containers.contains(role) else { return }
            for child in node.children { try inspect(child,depth+1) }
        }
        for window in windows { try inspect(window,0) }
        if distinguishMissing {
            if pages.isEmpty && otherSettings { throw OrbAXError.diagnostic(.otherSettings) }
            if pages.isEmpty { throw OrbAXError.noOpenModel }
            if pages.count > 1 { throw OrbAXError.diagnostic(.duplicateModels) }
        }
        guard pages.count == 1, let page = pages.first else { throw OrbAXError.page }
        var sawTitle = false
        var active: Group?
        var parts: [Group:[String]] = [:]
        func visitHeading(_ node:N) throws {
            let pieces = node.children.filter { $0.role == "AXStaticText" }.map(\.label)
            let title = normalized(pieces.joined())
            let name = title.isEmpty ? normalized(node.label) : title
            active = nil
            switch name {
            case "模型配额与用量","模型配额与用量刷新配额与点数数据","模型配额和用量",
                 "modelquota&usage","modelquotaandusage","modelquotas&usage","modelquotasandusage":
                guard !sawTitle else { throw OrbAXError.structure }
                sawTitle = true
            case "gemini模型","geminimodels": active = .gemini
            case "claude与gpt模型","claude和gpt模型","claude&gpt模型","claude&gptmodels","claudeandgptmodels":
                active = .thirdParty
            default: return
            }
            if let group = active {
                guard sawTitle, parts[group] == nil else { throw OrbAXError.groups }
                parts[group] = []
            }
        }
        func visit(_ node: N, _ depth: Int) throws {
            try check(depth)
            let role = node.role
            if role == "AXHeading" { try visitHeading(node); return }
            // Never traverse links, buttons, input controls, embedded web areas or secure fields.
            if textRoles.contains(role) {
                guard let group = active else { return }
                let text = node.label
                if !text.isEmpty { parts[group,default:[]].append(text) }
                return
            }
            guard containers.contains(role) else { return }
            let children = node.children
            let group = active
            let start = group.flatMap { parts[$0]?.count } ?? 0
            for child in children { try visit(child,depth+1) }
            // End the active section when leaving its containing card. Do not collect
            // text from adjacent sidebars, notifications or other settings surfaces.
            if group != active, let current = active, parts[current]?.isEmpty == false {
                active = nil
            }
            guard let group, active == group, ["AXGroup","AXListItem","AXGenericElement","AXRow"].contains(role),
                  !children.contains(where:{ ["AXSecureTextField","AXTextField","AXTextArea","AXWebArea"].contains($0.role) })
            else { return }
            let nested = parts[group,default:[]].dropFirst(start).joined(separator:" ")
            let own = node.label
            guard !own.isEmpty else { return }
            if nested.isEmpty {
                parts[group,default:[]].append(own)
            } else if normalized(own).contains("剩余") || normalized(own).hasSuffix("%") {
                let merged = combined([own,nested])
                parts[group,default:[]].replaceSubrange(start..., with:[merged])
            }
        }
        for child in page.quotaChildren { try visit(child,0) }
        guard page.isModelPage else { throw OrbAXError.page }
        guard sawTitle else { throw OrbAXError.structure }
        guard parts.count == Group.allCases.count else { throw OrbAXError.groups }
        var result: [Group:[Window:Double]] = [:]
        for group in Group.allCases {
            result[group] = try measurements(parts[group] ?? [])
        }
        return Self(readAt:now,values:result)
    }

    func reading(at now: Date) -> UsageOrbReading {
        var r = UsageOrbReading(provider:.antigravity,source:"Antigravity · 桌面直读",timestamp:readAt)
        guard (0..<120).contains(now.timeIntervalSince(readAt)) else {
            r.status = "已过期"
            r.notes = ["界面读数已失效，请重新读取。"]
            return r
        }
        guard Group.allCases.allSatisfy({ group in
            Window.allCases.allSatisfy { window in
                guard let p = values[group]?[window] else { return false }
                return (0...100).contains(p)
            }
        }) else {
            var empty = UsageOrbReading(provider:.antigravity,source:r.source,timestamp:nil)
            empty.status = "不可用"
            empty.notes = [OrbAXError.incomplete.hint]
            return empty
        }
        var measured: [Double] = []
        for group in Group.allCases {
            let items = Window.allCases.compactMap { window -> String? in
                guard let percent = values[group]?[window] else { return nil }
                measured.append(percent)
                return window.rawValue + " " + UsageOrbReading.formatted(percent)
            }
            r.notes.append(group.rawValue + " · " + items.joined(separator:" / "))
        }
        r.percent = measured.min()
        r.status = r.band == .low ? "低 · <30%" : r.band == .medium ? "中 · 30–<70%" : "高 · ≥70%"
        r.notes.append("球心取四项最低值。页面读取，可能是缓存，未确认联网刷新。")
        if let path {
            switch path {
            case .direct: r.notes.append("D01 · 已打开的模型页直读，无切换。")
            case .temporary: r.notes.append("D02 · 临时查看完成，已核对恢复状态。")
            case .foreground: r.notes.append("D03 · 置前后直读已打开的模型页，未操作页面。")
            }
        }
        if let pathReport, pathReport.nonRootCount > 0 { r.notes.append(pathReport.summary) }
        return r
    }
}

private struct NativeOrbNode: OrbAXNode {
    let element: AXUIElement
    let deadline: ContinuousClock.Instant
    var scopedOverlay: AXUIElement? = nil

    func copy(_ key: String) -> CFTypeRef? {
        guard !Task.isCancelled, ContinuousClock.now < deadline else { return nil }
        var value: CFTypeRef?
        AXUIElementSetMessagingTimeout(element,0.35)
        guard AXUIElementCopyAttributeValue(element,key as CFString,&value) == .success else { return nil }
        return value
    }
    var role: String { copy(kAXRoleAttribute) as? String ?? "" }
    func nodes(_ key: String) -> [Self] { validatedNodes(key) ?? [] }
    func validatedNodes(_ key: String) -> [Self]? {
        guard let list = copy(key) as? [AXUIElement], list.count <= 120 else { return nil }
        return list.map { Self(element:$0,deadline:deadline) }
    }
    var children: [Self] { nodes(kAXChildrenAttribute) }
    var otherSettings: Bool {
        guard role == "AXWebArea", let ref = copy(kAXURLAttribute),
              let url = (ref as? URL) ?? (ref as? String).flatMap(URL.init(string:)),
              let route = try? OrbPage.route(url) else { return false }
        return route.page == .general || route.page == .other
    }
    var isModelPage: Bool {
        guard role == "AXWebArea", let ref = copy(kAXURLAttribute) else { return false }
        if let url = ref as? URL { return OrbAXQuota.accepts(url) }
        guard let string = ref as? String, let url = URL(string:string) else { return false }
        return OrbAXQuota.accepts(url)
    }
    var label: String {
        let kind = role
        guard ["AXStaticText","AXText","AXHeading","AXGroup","AXListItem","AXRow",
               "AXGenericElement","AXProgressIndicator","AXValueIndicator"].contains(kind) else { return "" }
        // A number from AXValue alone is never a percentage. Only use explicit text.
        if kind == "AXHeading" {
            return (copy(kAXTitleAttribute) as? String) ?? (copy(kAXDescriptionAttribute) as? String) ?? ""
        }
        let keys = [kAXTitleAttribute,kAXDescriptionAttribute,kAXValueDescriptionAttribute,kAXValueAttribute]
        var fields: [String] = []
        for key in keys {
            guard let text = copy(key) as? String else { continue }
            let value = text.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !value.isEmpty, value.count <= 360 else { continue }
            fields.append(value)
        }
        return OrbAXQuota.combined(fields)
    }
}

enum AntigravityAX {
    private static func application() throws -> NSRunningApplication {
        guard AXIsProcessTrusted() else { throw OrbAXError.permission }
        let targets = NSRunningApplication.runningApplications(withBundleIdentifier:"com.google.antigravity")
            .filter { !$0.isTerminated && $0.bundleURL?.standardizedFileURL.path == "/Applications/Antigravity.app" }
        guard targets.count == 1, let app = targets.first, app.processIdentifier > 0 else {
            throw OrbAXError.notRunning
        }
        return app
    }

    static func read() async throws -> OrbAXQuota {
        try Task.checkCancellation()
        // Never ask macOS to prompt, activate a window, send keys or change any AX attribute.
        return try direct(try application(),distinguishMissing:false)
    }

    fileprivate static func direct(_ target:NSRunningApplication, distinguishMissing:Bool,
        confirm: (OrbWebMatch<NativeOrbNode>) throws -> Void = { _ in }) throws -> OrbAXQuota {
        try Task.checkCancellation()
        guard AXIsProcessTrusted() else { throw OrbAXError.permission }
        guard !target.isTerminated else { throw OrbAXError.notRunning }
        let pid = target.processIdentifier
        let deadline = ContinuousClock.now.advanced(by:.seconds(4))
        let root = NativeOrbNode(element:AXUIElementCreateApplication(pid),deadline:deadline)
        do {
            func identify(_ purpose:OrbWebAreas.Purpose) throws -> OrbWebMatch<NativeOrbNode> {
                guard let windows = root.validatedNodes(kAXWindowsAttribute) else {
                    throw OrbAXError.diagnostic(.windowList)
                }
                guard windows.allSatisfy({ $0.owned(by:pid) }) else { throw OrbAXError.diagnostic(.areaOwner) }
                return try OrbWebAreas.resolve(windows,purpose:purpose,pinClosed:confirm)
            }
            let match = try identify(distinguishMissing ? .oneClickProbe : .background)
            try confirm(match)
            var result = try OrbAXQuota.read([match.web],now:Date())
            result.pathReport = match.diagnostics
            // Never promote a disappearing page into a navigation request.
            let after = try identify(.background)
            try match.validate(after)
            try Task.checkCancellation()
            guard !target.isTerminated else { throw OrbAXError.notRunning }
            guard ContinuousClock.now < deadline else { throw OrbAXError.timeout }
            guard AXIsProcessTrusted() else { throw OrbAXError.permission }
            return result
        } catch {
            if ContinuousClock.now >= deadline { throw OrbAXError.timeout }
            throw error
        }
    }
}

extension NativeOrbNode: OrbWebNode {
    var webAddress:URL? {
        guard role == "AXWebArea", let ref = copy(kAXURLAttribute) else { return nil }
        return (ref as? URL) ?? (ref as? String).flatMap(URL.init(string:))
    }

    var provenEmpty: Bool {
        guard !Task.isCancelled, ContinuousClock.now < deadline else { return false }
        var count = 0
        return AXUIElementGetAttributeValueCount(element,kAXChildrenAttribute as CFString,&count) == .success && count == 0
    }
    var disabledAndUnfocused:Bool {
        copy(kAXEnabledAttribute) as? Bool == false && copy(kAXFocusedAttribute) as? Bool == false
    }
    var explicitlyHidden: Bool { copy(kAXHiddenAttribute) as? Bool == true }
    func same(as other:Self) -> Bool { CFEqual(element,other.element) }
    func owned(by pid:pid_t) -> Bool {
        var owner:pid_t = 0
        return pid > 0 && AXUIElementGetPid(element,&owner) == .success && owner == pid
    }
    func belongs(to window:Self) -> Bool {
        var webPID:pid_t = 0
        var ownerPID:pid_t = 0
        guard AXUIElementGetPid(element,&webPID) == .success,
              AXUIElementGetPid(window.element,&ownerPID) == .success,
              webPID > 0, webPID == ownerPID else { return false }
        if let owner = one(kAXWindowAttribute) { return owner.same(as:window) }
        // Some wrappers expose the containing window only via AXParent.
        var cursor = self
        for _ in 0..<20 {
            guard let parent = cursor.one(kAXParentAttribute) else { return false }
            if parent.same(as:window) { return true }
            guard !["AXApplication","AXWindow","AXWebArea","AXDialog","AXSheet"].contains(parent.role) else { return false }
            cursor = parent
        }
        return false
    }

    func one(_ key:String) -> Self? {
        guard let ref = copy(key), CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return Self(element:ref as! AXUIElement,deadline:deadline)
    }
    func named(_ names: [String]) -> Bool {
        for key in [kAXTitleAttribute,kAXDescriptionAttribute] {
            if let title = copy(key) as? String, names.contains(title) { return true }
        }
        return false
    }
    var quotaChildren: [Self] {
        if let scope = scopedOverlay { return [Self(element:scope,deadline:deadline)] }
        return children
    }

    var structuralChildren: [Self]? { validatedNodes(kAXChildrenAttribute) }
    var navigation: Bool {
        copy(kAXSubroleAttribute) as? String == "AXLandmarkNavigation"
    }
}

// Window references live only for this click. No titles, documents, child
// lists, text, values or URLs are requested from the previous application.
private struct ReturnWindow {
    let app: NSRunningApplication
    let root: NativeOrbNode
    let window: NativeOrbNode

    init(_ app:NSRunningApplication, deadline:ContinuousClock.Instant) throws {
        try OrbAXGate.source(app.processIdentifier,selfPID:ProcessInfo.processInfo.processIdentifier)
        guard !app.isTerminated, !app.isHidden, app.isActive, app.activationPolicy == .regular
        else { throw OrbAXError.diagnostic(.sourceApp) }
        let root = NativeOrbNode(element:AXUIElementCreateApplication(app.processIdentifier),deadline:deadline)
        guard let window = root.one(kAXFocusedWindowAttribute) else { throw OrbAXError.diagnostic(.sourceFocus) }
        self.app = app
        self.root = root
        self.window = window
        guard matches(focused:true) else { throw OrbAXError.diagnostic(.sourceState) }
    }

    func matches(focused:Bool) -> Bool {
        guard !app.isTerminated, !app.isHidden,
              let main = root.one(kAXMainWindowAttribute), CFEqual(main.element,window.element),
              window.role == "AXWindow", window.copy(kAXSubroleAttribute) as? String == "AXStandardWindow",
              window.copy(kAXMinimizedAttribute) as? Bool == false,
              window.copy(kAXModalAttribute) as? Bool == false,
              window.copy("AXFullScreen") as? Bool != true else { return false }
        if !focused { return true }
        guard let current = root.one(kAXFocusedWindowAttribute) else { return false }
        return CFEqual(current.element,window.element)
    }
}

private final class NativePageDriver: OrbFocusDriver {
    let target: NSRunningApplication
    let start: TimeInterval
    let root: NativeOrbNode
    let previousApp: NSRunningApplication
    var expected: OrbFront
    private var returning: ReturnWindow?
    private var original: AXUIElement?
    private var directMatch: OrbWebMatch<NativeOrbNode>?
    private var originalWeb: AXUIElement?
    private var origin: String?
    private var overlay: AXUIElement?
    private var closeButton: AXUIElement?

    init(_ app:NSRunningApplication, previous:NSRunningApplication, start:TimeInterval) {
        previousApp = previous
        expected = app.processIdentifier == previous.processIdentifier ? .target : .previous
        self.target = app
        self.start = start
        root = NativeOrbNode(element:AXUIElementCreateApplication(app.processIdentifier),
                             deadline:ContinuousClock.now.advanced(by:.seconds(10)))
    }

    private func quiet() throws {
        try Task.checkCancellation()
        guard AXIsProcessTrusted() else { throw OrbAXError.permission }
        guard ContinuousClock.now < root.deadline else { throw OrbAXError.timeout }
        guard !target.isTerminated, !previousApp.isTerminated else { throw OrbAXError.activity }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let events: [CGEventType] = [.mouseMoved,.leftMouseDown,.leftMouseUp,.rightMouseDown,.rightMouseUp,
            .otherMouseDown,.otherMouseUp,.leftMouseDragged,.rightMouseDragged,.otherMouseDragged,
            .scrollWheel,.keyDown,.keyUp,.flagsChanged]
        // Read elapsed times and pressed-button flags only. The hardware
        // source is a second veto, never a substitute for session checks.
        for source:CGEventSourceStateID in [.combinedSessionState,.hidSystemState] {
            let held = [CGMouseButton.left,.right,.center].contains {
                CGEventSource.buttonState(source,button:$0)
            }
            guard events.allSatisfy({ event in
                let idle = CGEventSource.secondsSinceLastEventType(source,eventType:event)
                return OrbPageRead.quiet(elapsed:elapsed,idle:idle,held:held)
            }) else { throw OrbAXError.activity }
        }
    }

    func direct() throws -> OrbAXQuota {
        try quiet()
        let result = try AntigravityAX.direct(target,distinguishMissing:true) { fresh in
            try self.quiet()
            if let old = self.directMatch {
                if old.page == .closed && fresh.page == .models {
                    try old.validateIdentity(fresh)
                } else { try old.validate(fresh) }
            }
            self.directMatch = fresh
        }
        try quiet()
        return result
    }

    func foreground() throws -> OrbFront {
        try quiet()
        guard let active = NSWorkspace.shared.frontmostApplication else { throw OrbAXError.activity }
        if active.processIdentifier == target.processIdentifier { return .target }
        if active.processIdentifier == previousApp.processIdentifier { return .previous }
        throw OrbAXError.activity
    }

    func waitForFocus() throws {
        Thread.sleep(forTimeInterval:0.055)
        try quiet()
    }

    func check() throws {
        guard try foreground() == expected else { throw OrbAXError.activity }
        if expected == .target {
            guard target.isActive, !target.isHidden, root.copy(kAXFrontmostAttribute) as? Bool == true
            else { throw OrbAXError.activity }
        } else {
            guard previousApp.isActive, !previousApp.isHidden else { throw OrbAXError.activity }
        }
        try quiet()
    }

    func verifyWindow() throws {
        try check()
        if let returning, !returning.matches(focused:expected == .previous) {
            throw OrbAXError.focusRestore
        }
        _ = try checkedWindow()
        try check()
    }

    func request(_ destination: OrbFront) throws -> Bool {
        guard expected != destination else { throw OrbAXError.activity }
        try check()
        if destination == .target {
            guard returning == nil else { throw OrbAXError.activity }
            returning = try ReturnWindow(previousApp,deadline:root.deadline)
        }
        guard returning != nil else { throw OrbAXError.diagnostic(.sourceApp) }
        try verifyWindow()
        let app = destination == .target ? target : previousApp
        // Never force activation, raise an arbitrary window, synthesize keys,
        // unhide, resize, launch or retry. Poll for actual foreground changes.
        try check()
        return app.activate(options:[])
    }

    private func checkedWindow() throws -> NativeOrbNode {
        try check()
        guard !target.isHidden else { throw original == nil ? OrbAXError.diagnostic(.hidden) : .activity }
        guard let windows = root.validatedNodes(kAXWindowsAttribute) else {
            throw original == nil ? OrbAXError.diagnostic(.windowList) : .activity
        }
        let window:NativeOrbNode
        do {
            window = try OrbAXGate.unique(windows,same:{ CFEqual($0.element,$1.element) },
                                          empty:.noWindow,multiple:.manyWindows)
            if let original, !CFEqual(window.element,original) { throw OrbAXError.activity }
            let main = root.one(kAXMainWindowAttribute)
            let focus = expected == .target ? root.one(kAXFocusedWindowAttribute) : nil
            try OrbAXGate.window(role:window.role,subrole:window.copy(kAXSubroleAttribute) as? String,
                minimized:window.copy(kAXMinimizedAttribute) as? Bool,
                modal:window.copy(kAXModalAttribute) as? Bool,fullscreen:window.copy("AXFullScreen") as? Bool,
                children:window.structuralChildren?.map(\.role),
                mainMatches:main.map { CFEqual($0.element,window.element) },
                foreground:expected == .target,focusMatches:focus.map { CFEqual($0.element,window.element) })
        } catch {
            try check()
            // A window that changes after validation must not be driven or
            // closed. Preserve specific diagnostics for the first focus check.
            if original != nil, error as? OrbAXError != .diagnostic(.focusMissing),
               error as? OrbAXError != .diagnostic(.focusMismatch) { throw OrbAXError.activity }
            throw error
        }
        original = window.element
        return window
    }

    private func context() throws -> OrbWebMatch<NativeOrbNode> {
        let window = try checkedWindow()
        guard expected == .target else { throw OrbAXError.activity }
        guard window.owned(by:target.processIdentifier) else { throw OrbAXError.lost(.areaOwner) }
        let route = try OrbWebAreas.resolve([window],purpose:.navigation)
        try directMatch?.validateIdentity(route)
        let web = route.web
        try OrbAXGate.unchanged(originalWeb,web.element,same:{ CFEqual($0,$1) },issue:.staleWeb)
        try OrbAXGate.unchanged(origin,route.origin,same:==,issue:.originChanged)
        originalWeb = web.element
        origin = route.origin
        try check()
        return route
    }

    private func controls(_ web:NativeOrbNode) throws -> (group:NativeOrbNode, close:NativeOrbNode,
                                                          general:NativeOrbNode, models:NativeOrbNode) {
        let found = try web.settings()
        try OrbAXGate.unchanged(overlay,found.group.element,same:{ CFEqual($0,$1) },issue:.stalePanel)
        try OrbAXGate.unchanged(closeButton,found.close.element,same:{ CFEqual($0,$1) },issue:.stalePanel)
        overlay = found.group.element
        closeButton = found.close.element
        return found
    }

    func page() throws -> OrbPage { try context().page }

    func press(_ action:OrbPageAction, from:OrbPage) throws {
        guard expected == .target else { throw OrbAXError.activity }
        try verifyWindow()
        let current = try context()
        guard current.page == from else { throw OrbAXError.activity }
        func resolve(_ web:NativeOrbNode) throws -> NativeOrbNode {
            switch (action,from) {
            case (.open,.closed): return try web.settingsCommand(menuBar:root.one(kAXMenuBarAttribute))
            case (.models,.general): return try controls(web).models
            case (.general,.models): return try controls(web).general
            case (.close,.general),(.close,.models),(.close,.other): return try controls(web).close
            default: throw OrbAXError.unsafeWindow
            }
        }
        let originalButton = try resolve(current.web)
        let fresh = try context()
        guard fresh.page == from else { throw OrbAXError.activity }
        let button = try resolve(fresh.web)
        try OrbAXGate.unchanged(originalButton.element,button.element,same:{ CFEqual($0,$1) },issue:.staleControl)
        guard button.copy(kAXEnabledAttribute) as? Bool == true else { throw OrbAXError.diagnostic(.disabled) }
        try check()
        guard AXUIElementPerformAction(button.element,kAXPressAction as CFString) == .success else {
            // An unacknowledged open may still arrive. Never guess ownership.
            throw action == .open ? OrbAXError.restore : OrbAXError.diagnostic(.action)
        }
    }

    func sample() throws -> OrbAXQuota {
        let current = try context()
        guard current.page == .models else { throw OrbAXError.page }
        var web = current.web
        web.scopedOverlay = try controls(web).group.element
        try check()
        var result = try OrbAXQuota.read([web],now:Date())
        result.pathReport = current.diagnostics
        return result
    }

    func pause() throws {
        Thread.sleep(forTimeInterval:0.14)
        try check()
    }
}

extension AntigravityAX {
    // Capture in the button handler, before scheduling work or updating the panel.
    @MainActor static func captureClick(_ start:TimeInterval) -> OrbConnections.AXReader {
        let previous = NSWorkspace.shared.frontmostApplication
        return { try await readOnce(start,previous:previous) }
    }

    @concurrent private static func readOnce(_ start:TimeInterval,previous:NSRunningApplication?) async throws -> OrbAXQuota {
        let target = try application()
        guard let previous else { throw OrbAXError.diagnostic(.sourceApp) }
        try await Task.sleep(for:.milliseconds(950))
        return try OrbFocusRead.run(NativePageDriver(target,previous:previous,start:start))
    }
}
