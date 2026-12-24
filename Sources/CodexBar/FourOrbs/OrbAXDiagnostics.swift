import Foundation

// The diagnostic payload is a closed vocabulary. No underlying error, URL,
// title, process name, AX description or user string is ever interpolated.
enum OrbAXDiagnostic: String, CaseIterable, Sendable {
    case selfFront = "F06 · 点击时四球自身置前，无法确定要返回的应用"
    case staleWeb = "E06 · 网页区域已更换或失效"
    case originChanged = "P11 · 本机页面来源已变化"
    case stalePanel = "C07 · 设置面板或关闭控件已更换"
    case staleControl = "C08 · 操作前控件身份已变化"
    case hidden = "W01 · 目标应用已隐藏"
    case windowList = "W02 · 无法核实窗口列表"
    case noWindow = "W03 · 未找到窗口"
    case manyWindows = "W04 · 多个不同窗口，无法排除辅助窗口"
    case windowRole = "W05 · 窗口角色无法确认"
    case windowType = "W06 · 未确认标准窗口类型"
    case minimizedUnknown = "W07 · 最小化状态未知"
    case minimized = "W08 · 窗口已最小化"
    case modalUnknown = "W09 · 模态状态未知"
    case modal = "W10 · 窗口处于模态状态"
    case fullScreen = "W11 · 窗口处于全屏"
    case sheet = "W12 · 检测到附属对话框"
    case dialog = "W13 · 检测到对话框，无法排除阻塞"
    case mainMismatch = "W14 · 主窗口与候选窗口不一致"
    case focusMissing = "W15 · 置前后未确认焦点窗口"
    case focusMismatch = "W16 · 置前后的焦点窗口不匹配"
    case windowChildren = "W17 · 无法核实窗口子控件"
    case opaquePeer = "E07 · 多区域中存在地址不可核实的区域"
    case noLocalArea = "E08 · 未发现符合要求的本机应用区域"
    case areaOwner = "E09 · 无法确认区域与窗口的归属"
    case nestedArea = "E11 · 嵌套区域不符合只读条件，未操作页面"
    case hiddenArea = "E10 · 目标区域已隐藏，可能是旧视图"
    case closedRoute = "B01 · 已识别本机页面，但未检测到模型页打开标记"
    case areaMissing = "E01 · 未识别网页区域"
    case areaMultiple = "E02 · 多个本机候选区域，无法确认唯一目标"
    case areaLimit = "E03 · 网页区域层级或数量超限"
    case areaAddress = "E04 · 网页区域缺少可验证的地址"
    case areaTree = "E05 · 网页区域结构不完整"
    case invalidOrigin = "P01 · 无法确认本机页面来源"
    case invalidPort = "P02 · 本机页面端口无效"
    case invalidPath = "P03 · 页面路径不在允许范围"
    case fragment = "P04 · 页面含未支持的片段"
    case openFlag = "P05 · 设置开关状态不明确"
    case duplicateScreen = "P06 · 设置页面标记重复"
    case otherSettings = "P07 · 已有其他设置页打开，保留原页"
    case duplicateModels = "P08 · 检测到多个模型页"
    case changedPage = "P09 · 读取期间模型页已变化"
    case notReady = "P10 · 切换后页面状态未稳定"
    case sourceApp = "F01 · 无法确认原前台应用"
    case sourceFocus = "F02 · 原应用没有可确认的焦点窗口"
    case sourceState = "F03 · 原窗口状态不支持安全返回"
    case settingsEntry = "C01 · 无法确认唯一的设置入口"
    case settingsPanel = "C02 · 无法确认唯一的设置面板"
    case close = "C03 · 无法确认唯一的面板关闭按钮"
    case tabs = "C04 · 无法确认唯一的通用和模型标签"
    case disabled = "C05 · 目标控件未确认可用"
    case action = "C06 · 未收到控件操作确认"
}

// Only identical AX references may be coalesced, never distinct windows
// with similar metadata. Unknown negative assertions cannot authorize a press.
enum OrbAXGate {
    static func source(_ pid:Int32, selfPID:Int32) throws {
        guard pid > 0 else { throw OrbAXError.diagnostic(.sourceApp) }
        guard pid != selfPID else { throw OrbAXError.diagnostic(.selfFront) }
    }

    static func unchanged<T>(_ old:T?, _ current:T, same:(T,T) -> Bool, issue:OrbAXDiagnostic) throws {
        if let old, !same(old,current) { throw OrbAXError.lost(issue) }
    }

    static func unique<T>(_ candidates: [T], same:(T,T) -> Bool,
                          empty:OrbAXDiagnostic, multiple:OrbAXDiagnostic) throws -> T {
        guard let first = candidates.first else { throw OrbAXError.diagnostic(empty) }
        guard candidates.dropFirst().allSatisfy({ same(first,$0) }) else {
            throw OrbAXError.diagnostic(multiple)
        }
        return first
    }

    static func window(role:String, subrole:String?, minimized:Bool?, modal:Bool?,
                       fullscreen:Bool?, children:[String]?, mainMatches:Bool?,
                       foreground:Bool, focusMatches:Bool?) throws {
        guard role == "AXWindow" else { throw OrbAXError.diagnostic(.windowRole) }
        guard subrole == "AXStandardWindow" else { throw OrbAXError.diagnostic(.windowType) }
        guard let minimized else { throw OrbAXError.diagnostic(.minimizedUnknown) }
        guard !minimized else { throw OrbAXError.diagnostic(.minimized) }
        guard let modal else { throw OrbAXError.diagnostic(.modalUnknown) }
        guard !modal else { throw OrbAXError.diagnostic(.modal) }
        guard fullscreen != true else { throw OrbAXError.diagnostic(.fullScreen) }
        guard let children, !children.isEmpty, !children.contains("") else {
            throw OrbAXError.diagnostic(.windowChildren)
        }
        guard !children.contains("AXSheet") else { throw OrbAXError.diagnostic(.sheet) }
        guard !children.contains("AXDialog") else { throw OrbAXError.diagnostic(.dialog) }
        guard mainMatches != false else { throw OrbAXError.diagnostic(.mainMismatch) }
        if foreground {
            guard let focusMatches else { throw OrbAXError.diagnostic(.focusMissing) }
            guard focusMatches else { throw OrbAXError.diagnostic(.focusMismatch) }
        }
    }
}
