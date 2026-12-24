import Foundation

// This is the only path information eligible to leave an AX scan. No strings
// copied from a URL, host/port, query item, AX attribute, PID or window survive.
struct OrbPathReport: Equatable, Sendable {
    enum Stage:String, Sendable { case read = "直读", probe = "切换前", navigation = "导航" }
    enum Shape:String, Sendable {
        case root = "根页", entry = "入口型", asset = "资源型", single = "单段"
        case multi = "多段", encoded = "编码型", abnormal = "异常型"
        case blank = "空白", remote = "非本机", missing = "无地址", rejected = "来源无效"
    }
    enum Signal:String, Sendable {
        case models = "模型标记", closed = "关闭标记", settings = "其他设置"
        case none = "无标记", conflict = "标记异常", unexamined = "未分类"
    }
    struct Bucket:Hashable, Sendable {
        let shape:Shape
        let signal:Signal
        var nonRoot:Bool {
            switch shape {
            case .entry,.asset,.single,.multi,.encoded,.abnormal: true
            default: false
            }
        }
    }
    let stage:Stage
    private(set) var counts:[Bucket:Int] = [:]
    private(set) var inert = 0
    private(set) var nested = 0
    var total:Int { counts.values.reduce(0,+) }
    var nonRootCount:Int { counts.filter { $0.key.nonRoot }.values.reduce(0,+) }
    var modelHints:Int { counts.filter { $0.key.signal == .models }.values.reduce(0,+) }
    var hasUnresolvedModel:Bool {
        counts.keys.contains { $0.nonRoot && [.models,.conflict,.settings].contains($0.signal) }
    }
    var rejection:String {
        if modelHints > 1 { return "P03-X · 多区域含模型标记，目标不唯一" }
        if counts.keys.contains(where:{ $0.nonRoot && $0.signal == .models }) {
            return "P03-M · 非根路径含模型标记，未核实目标"
        }
        if hasUnresolvedModel { return "P03-Q · 非根路径含其他设置或冲突标记" }
        if nonRootCount > 0 && counts.keys.filter({ $0.nonRoot }).allSatisfy({ $0.shape == .asset }) {
            return "P03-S · 资源型路径未能确认是独立静态区域"
        }
        return "P03-U · 非根路径用途未确认"
    }
    mutating func record(_ bucket:Bucket, nested:Bool = false) {
        counts[bucket,default:0] += 1
        if nested { self.nested += 1 }
    }
    mutating func markInert() { inert += 1 }
    var summary:String {
        let rows = counts.map { key,number in
            let suffix = key.signal == .unexamined ? "" : "·" + key.signal.rawValue
            return key.shape.rawValue + suffix + "×" + String(number)
        }.sorted()
        var prefix = [stage.rawValue, "区域 " + String(total)]
        if nested > 0 { prefix.append("嵌套 " + String(nested)) }
        if inert > 0 { prefix.append("已核实静态 " + String(inert)) }
        return (prefix + rows).joined(separator:" / ")
    }

    static func classify(_ url:URL?) -> Bucket {
        guard let url else { return Bucket(shape:.missing,signal:.unexamined) }
        if url.absoluteString == "about:blank" { return Bucket(shape:.blank,signal:.unexamined) }
        guard let c = try? OrbPage.localComponents(url) else {
            return Bucket(shape:isRemotePeer(url) ? .remote : .rejected,signal:.unexamined)
        }
        let path = c.percentEncodedPath
        let form:Shape
        if path.isEmpty || path == "/" { form = .root }
        else if path.contains("%") { form = .encoded }
        else if !path.hasPrefix("/") || path.contains("//") || path.contains("\\")
                  || path.split(separator:"/").contains(where:{ $0 == "." || $0 == ".." }) { form = .abnormal }
        else if ["/index.html","/index.htm"].contains(path) { form = .entry }
        else if assetShape(path) { form = .asset }
        else { form = path.split(separator:"/").count == 1 ? .single : .multi }

        let items = c.queryItems ?? []
        let flag = items.filter { $0.name == "settingsOpen" }.map(\.value)
        let screen = items.filter { $0.name == "settingsScreen" }.map(\.value)
        let signal:Signal
        if c.fragment != nil || screen.count > 1 || flag.count > 1 { signal = .conflict }
        else if flag == ["true"] && screen == ["Models"] { signal = .models }
        else if flag == ["true"] { signal = .settings }
        else if flag == ["false"] { signal = .closed }
        else if flag.isEmpty && screen.isEmpty { signal = .none }
        else { signal = .conflict }
        return Bucket(shape:form,signal:signal)
    }

    static func isRemotePeer(_ url:URL) -> Bool {
        guard let c = URLComponents(url:url,resolvingAgainstBaseURL:false),
              c.scheme == "https", let host = c.host, !host.isEmpty, c.user == nil, c.password == nil
        else { return false }
        return !["localhost","127.0.0.1","::1","[::1]"].contains(host)
    }

    // Shape is a diagnostic only. A filename never proves that a view is inert.
    private static func assetShape(_ path:String) -> Bool {
        if path == "/favicon.ico" { return true }
        let parts = path.split(separator:"/",omittingEmptySubsequences:false)
        guard parts.count == 3, parts[0].isEmpty, parts[1] == "assets" else { return false }
        let name = parts[2].split(separator:".",omittingEmptySubsequences:false)
        guard name.count == 2, (1...96).contains(name[0].count),
              name[0].utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                                        (48...57).contains($0) || $0 == 45 || $0 == 95 })
        else { return false }
        return ["png","ico","woff2","css"].contains(String(name[1]))
    }

    static func assetOrigin(_ url:URL) -> String? {
        guard let c = try? OrbPage.localComponents(url), let host = c.host, let port = c.port,
              c.query == nil, c.fragment == nil, assetShape(c.percentEncodedPath)
        else { return nil }
        return host + ":" + String(port)
    }
}
