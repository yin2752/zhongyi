import Foundation

// A page read is not evidence of a server refresh. There is deliberately no
// "network success" state. Only the explicit button can create this transaction.
enum OrbPage: Equatable {
    case closed, general, models, other

    static func localComponents(_ url:URL) throws -> URLComponents {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.scheme == "http", let host = c.host, ["localhost","127.0.0.1"].contains(host),
              c.user == nil, c.password == nil else { throw OrbAXError.diagnostic(.invalidOrigin) }
        guard let port = c.port, (1...65535).contains(port) else { throw OrbAXError.diagnostic(.invalidPort) }
        return c
    }

    static func route(_ url: URL) throws -> (origin: String, page: Self) {
        let c = try localComponents(url)
        guard let host = c.host, let port = c.port else { throw OrbAXError.diagnostic(.invalidOrigin) }
        guard ["","/"].contains(c.percentEncodedPath) else { throw OrbAXError.diagnostic(.invalidPath) }
        guard c.fragment == nil else { throw OrbAXError.diagnostic(.fragment) }
        let items = c.queryItems ?? []
        let flag = items.filter { $0.name == "settingsOpen" }.map(\.value)
        let screen = items.filter { $0.name == "settingsScreen" }.map(\.value)
        let origin = "\(host):\(port)"
        guard screen.count <= 1 else { throw OrbAXError.diagnostic(.duplicateScreen) }
        if flag == ["false"] || (flag.isEmpty && screen.isEmpty) { return (origin,.closed) }
        guard flag == ["true"] else { throw OrbAXError.diagnostic(.openFlag) }
        if screen == ["Models"] { return (origin,.models) }
        if screen == ["General"] { return (origin,.general) }
        return (origin,.other)
    }
}

enum OrbPageAction: Equatable { case open, models, general, close }
protocol OrbPageDriver: AnyObject {
    func check() throws
    func page() throws -> OrbPage
    func press(_ action: OrbPageAction, from: OrbPage) throws
    func sample() throws -> OrbAXQuota
    func pause() throws
}

enum OrbPageRead {
    // Idle durations only. Do not install an event tap or inspect key contents.
    static func quiet(elapsed: Double, idle: Double, held: Bool) -> Bool {
        elapsed.isFinite && elapsed >= 0.8 && idle.isFinite && idle >= elapsed && !held
    }

    static func run(_ driver: OrbPageDriver, requireClosed: Bool = false) throws -> OrbAXQuota {
        func state() throws -> OrbPage {
            try driver.check()
            return try driver.page()
        }
        func wait(_ predicate: (OrbPage) -> Bool) throws -> OrbPage {
            for _ in 0..<12 {
                try driver.pause()
                let page = try state()
                if predicate(page) { return page }
            }
            throw OrbAXError.timeout
        }
        func read() throws -> OrbAXQuota {
            guard try state() == .models else { throw OrbAXError.page }
            let first = try driver.sample()
            try driver.pause()
            guard try state() == .models else { throw OrbAXError.page }
            let second = try driver.sample()
            guard first.values == second.values else { throw OrbAXError.ambiguous }
            guard second.reading(at:second.readAt).percent != nil else { throw OrbAXError.incomplete }
            guard try state() == .models else { throw OrbAXError.page }
            return second
        }

        let initial = try state()
        if requireClosed && initial != .closed { throw OrbAXError.diagnostic(.changedPage) }
        if initial == .models { return try read() }
        guard initial == .closed else { throw OrbAXError.unsafeWindow }
        var firstTab: OrbPage?
        var switched = false
        func restore() throws {
            var current = try state()
            guard current != .closed else { throw OrbAXError.restore }
            if switched && current == .models {
                try driver.press(.general,from:.models)
                current = try wait { $0 == .general }
            }
            guard current == firstTab else { throw OrbAXError.restore }
            try driver.press(.close,from:current)
            _ = try wait { $0 == .closed }
        }

        // Never repeat an AXPress, even if the target timed out replying.
        let result: Result<OrbAXQuota,Error>
        try driver.press(.open,from:.closed)
        do {
            let tab = try wait { $0 != .closed }
            firstTab = tab
            switch tab {
            case .general:
                switched = true
                try driver.press(.models,from:.general)
                _ = try wait { $0 == .models }
            case .models: break
            default: throw OrbAXError.page
            }
            try driver.pause()
            result = .success(try read())
        } catch let issue as OrbAXError where issue.stopsActions { throw issue }
          catch is CancellationError { throw CancellationError() }
          catch { result = .failure(error) }

        // Even a failed read needs cleanup. Never compete with a user, close an
        // unrelated window or return a reading if restoration is uncertain.
        do {
            guard firstTab != nil else { throw OrbAXError.restore }
            try restore()
        } catch let issue as OrbAXError where issue.stopsActions { throw issue }
          catch is CancellationError { throw CancellationError() }
          catch { throw OrbAXError.recoveryFailure(result,cleanup:error,focus:false) }
        return try result.get()
    }
}


protocol OrbControlNode {
    var role: String { get }
    var children: [Self] { get }
    var navigation: Bool { get }
    func named(_ names:[String]) -> Bool
    var structuralChildren: [Self]? { get }
}

extension OrbControlNode {
    var structuralChildren:[Self]? { children }

    // Match the passive reader's structural wrappers, but never descend a
    // web area or dialog. Duplicate identities are checked by the caller.
    func webAreas(passive:Bool = false) throws -> [Self] {
        let containers: Set<String> = ["AXGroup","AXScrollArea","AXSplitGroup","AXSection","AXList","AXListItem",
                                       "AXRow","AXCell","AXGenericElement","AXScrollView"]
        let wrappers:Set<String> = ["AXTabGroup","AXLayoutArea","AXLayoutItem","AXBrowser"]
        var result:[Self] = []
        var budget = 420
        func visit(_ node:Self,_ depth:Int) throws {
            guard depth < 20 else { throw OrbAXError.diagnostic(.areaLimit) }
            try Task.checkCancellation()
            guard let children = node.structuralChildren else { throw OrbAXError.diagnostic(.areaTree) }
            for child in children {
                budget -= 1
                guard budget >= 0 else { throw OrbAXError.diagnostic(.areaLimit) }
                let role = child.role
                switch role {
                case "AXWebArea": result.append(child)
                case "AXSheet" where passive, "AXDialog" where passive: try visit(child,depth+1)
                case "AXSheet": throw OrbAXError.diagnostic(.sheet)
                case "AXDialog": throw OrbAXError.diagnostic(.dialog)
                case "": throw OrbAXError.diagnostic(.areaTree)
                default: if containers.contains(role) || wrappers.contains(role) { try visit(child,depth+1) }
                }
            }
        }
        try visit(self,0)
        return result
    }

    // Only descend structural containers, never links, fields, nested web
    // areas or arbitrary button contents. No title or value on the main page.
    func descendants(_ kind: String, depth: Int) throws -> [Self] {
        var result: [Self] = []
        var budget = 180
        func walk(_ node: Self, _ left: Int) throws {
            guard left > 0 else { return }
            for child in node.children {
                budget -= 1
                guard budget >= 0 else { throw OrbAXError.structure }
                let role = child.role
                if role == kind { result.append(child) }
                if ["AXGroup","AXSplitGroup","AXScrollArea","AXGenericElement"].contains(role) {
                    try walk(child,left-1)
                }
            }
        }
        try walk(self,depth)
        return result
    }

    func settings() throws -> (group:Self, close:Self, general:Self, models:Self) {
        // Settings may be the group name or a direct heading in Chromium.
        let candidates = try descendants("AXGroup",depth:3).filter { node in
            let direct = node.children
            guard direct.contains(where:{ $0.role == "AXButton" }) else { return false }
            return direct.contains { $0.role == "AXHeading" && $0.named(["设置","Settings"]) }
                || node.named(["设置","Settings"])
        }
        guard candidates.count == 1, let group = candidates.first else { throw OrbAXError.diagnostic(.settingsPanel) }
        let close = group.children.filter { $0.role == "AXButton" && $0.named(["关闭","Close"]) }
        guard close.count == 1 else { throw OrbAXError.diagnostic(.close) }
        let buttons = try group.descendants("AXButton",depth:4)
        let general = buttons.filter { $0.named(["通用","General"]) }
        let models = buttons.filter { $0.named(["模型","Models"]) }
        guard general.count == 1, models.count == 1 else { throw OrbAXError.diagnostic(.tabs) }
        return (group,close[0],general[0],models[0])
    }

    func settingsCommand(menuBar:Self?) throws -> Self {
        if let bar = menuBar, bar.role == "AXMenuBar" {
            let app = bar.children.filter { $0.role == "AXMenuBarItem" && $0.named(["Antigravity"]) }
            guard app.count <= 1 else { throw OrbAXError.diagnostic(.settingsEntry) }
            let menus = app.first?.children.filter { $0.role == "AXMenu" } ?? []
            guard menus.count <= 1 else { throw OrbAXError.diagnostic(.settingsEntry) }
            let commands = menus.first?.children.filter {
                $0.role == "AXMenuItem" && $0.named(["设置…","设置...","设置","Settings…","Settings...",
                                                    "Settings","Preferences…","偏好设置…"])
            } ?? []
            guard commands.count <= 1 else { throw OrbAXError.diagnostic(.settingsEntry) }
            if let command = commands.first { return command }
        }
        // No arbitrary Settings buttons in documents, messages or web content.
        let navigation = try descendants("AXGroup",depth:4).filter(\.navigation)
        guard navigation.count == 1 else { throw OrbAXError.diagnostic(.settingsEntry) }
        let commands = try navigation[0].descendants("AXButton",depth:3).filter { $0.named(["设置","Settings"]) }
        guard commands.count == 1 else { throw OrbAXError.diagnostic(.settingsEntry) }
        return commands[0]
    }
}
