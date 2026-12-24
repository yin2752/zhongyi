import AppKit
import CodexBarCore
import ImageIO
import Vision

// A user-selected crop of Settings > Models. No account, clipboard, screen or app discovery.
struct DesktopQuota: Sendable {
    let date: Date
    let values: [Double]
    static let lifetime: TimeInterval = 30 * 60
    enum Problem: Error { case invalid, stale, unclear }

    init(date: Date, values: [Double], now: Date) throws {
        guard date <= now, now.timeIntervalSince(date) < Self.lifetime else { throw Problem.stale }
        guard (1...8).contains(values.count), values.allSatisfy({ (0...100).contains($0) })
            else { throw Problem.unclear }
        self.date = date
        self.values = values
    }

    func reading(at now: Date) -> UsageOrbReading {
        var result = UsageOrbReading(provider:.antigravity, source:"Antigravity · 桌面截图",timestamp:date)
        guard now >= date, now.timeIntervalSince(date) < Self.lifetime else {
            result.status = "已过期"
            result.notes = ["截图读数已失效。请重新截取模型额度卡。"]
            return result
        }
        result.percent = values.min()
        result.status = "截图 · " + (result.band == .low ? "低" : result.band == .medium ? "中" : "高")
        result.notes = ["选中剩余比例 " + values.map(UsageOrbReading.formatted).joined(separator:"、"),
                        "取所选最低值，仅代表截图当时的窗口。时间取文件时间，30 分钟后失效，实际额度可能已变。"]
        return result
    }

    static func candidates(_ lines: [String]) throws -> [Double] {
        let text = lines.joined(separator:" ").precomposedStringWithCompatibilityMapping.lowercased()
        // Reject the entire crop on conflicting context. Never infer a percent from a bar or count.
        if ["context","used","consumed","utilization","已用","使用率","已使用","消耗","上下文","占用","已耗","已使用量"].contains(where:text.contains) {
            throw Problem.unclear
        }
        let regex = try NSRegularExpression(pattern:#"(?<![0-9.,+−<>≤≥/-])([0-9]{1,3}(?:\.[0-9]{1,2})?)\s*%"#)
        let matches = regex.matches(in:text,range:NSRange(text.startIndex..., in:text))
        let values = matches.compactMap { Double((text as NSString).substring(with:$0.range(at:1))) }
        guard !values.isEmpty, values.count <= 8, values.count == text.filter({ $0 == "%" }).count,
              values.allSatisfy({ (0...100).contains($0) }) else { throw Problem.unclear }
        return values
    }

    static func scan(_ url: URL, now: Date) throws -> DesktopQuota {
        guard url.isFileURL else { throw Problem.invalid }
        let info = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,
                                                   .creationDateKey,.contentModificationDateKey,.isUbiquitousItemKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, info.isUbiquitousItem != true,
              let size = info.fileSize, (1...12_000_000).contains(size),
              let date = [info.creationDate,info.contentModificationDate].compactMap({$0}).min() else { throw Problem.invalid }
        guard date <= now, now.timeIntervalSince(date) < lifetime else { throw Problem.stale }
        guard let source = CGImageSourceCreateWithURL(url as CFURL,nil),
              let meta = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width = meta[kCGImagePropertyPixelWidth] as? Int,
              let height = meta[kCGImagePropertyPixelHeight] as? Int,
              (1...4096).contains(width), (1...4096).contains(height),
              let image = CGImageSourceCreateImageAtIndex(source,0,nil) else { throw Problem.invalid }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["zh-Hans","en-US"]
        try VNImageRequestHandler(cgImage:image).perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return try DesktopQuota(date:date,values:candidates(lines),now:now)
    }

    @MainActor static func chooseFile() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Antigravity · 读取桌面模型额度"
        panel.message = "用 ⇧⌘4 截取「设置 → 模型」的剩余百分比。仅选本地新截图，不要包含账户、凭据、上下文或聊天。仅本机识别，不保存图片副本。"
        panel.allowedContentTypes = [.png,.jpeg]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.resolvesAliases = false
        panel.level = .modalPanel
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url
    }

    @MainActor static func review(_ outcome: Result<DesktopQuota,Error>) -> DesktopQuota? {
        do {
            let found = try outcome.get()
            let confirm = NSAlert()
            confirm.messageText = "请对照 Antigravity 的模型额度卡"
            confirm.informativeText = "只勾选确认无误的剩余百分比。排除已用、上下文和积分。多选显示最低值。\n文件时间 " + found.date.formatted(date:.numeric,time:.standard)
            let buttons = found.values.map { NSButton(checkboxWithTitle:"剩余 " + UsageOrbReading.formatted($0),target:nil,action:nil) }
            let stack = NSStackView(views:buttons)
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.frame = NSRect(x:0,y:0,width:285,height:buttons.count * 28)
            confirm.accessoryView = stack
            confirm.addButton(withTitle:"取消")
            confirm.addButton(withTitle:"使用勾选值")
            confirm.window.level = .modalPanel
            guard confirm.runModal() == .alertSecondButtonReturn else { return nil }
            let chosen = zip(found.values,buttons).compactMap { $1.state == .on ? $0 : nil }
            guard !chosen.isEmpty else { return nil }
            return try DesktopQuota(date:found.date,values:chosen,now:Date())
        } catch {
            let warning = NSAlert()
            warning.messageText = "未导入新额度"
            switch error {
            case Problem.stale: warning.informativeText = "文件时间异常或超过 30 分钟。请重新截图。"
            case Problem.unclear: warning.informativeText = "请只截取明确的剩余百分比。没有可核对的数字时，不能从进度条推算。"
            default: warning.informativeText = "无法识别这张图片。请选择本地 PNG 或 JPEG 额度截图。"
            }
            warning.window.level = .modalPanel
            warning.runModal()
            return nil
        }
    }
}
