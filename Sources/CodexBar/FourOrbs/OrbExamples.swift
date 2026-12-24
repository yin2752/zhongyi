import CodexBarCore
import Foundation
enum OrbExamples {
    static func rows(_ demo: Bool) -> [UsageOrbReading] {
        UsageOrbReading.order.map { p in
            let label: String
            let info: String
            let percent: Double
            switch p {
            case .gemini:
                label = "Gemini App · 聊天额度"
                info = "仅限 Gemini App，不包含 Gemini CLI。"
                percent = 29
            case .antigravity:
                #if COCKPIT_ONCE
                label = "Antigravity · 本地服务"
                info = "单次验证版仅检查服务身份和端口。无会话授权，无法查询真实额度。"
                #else
                label = demo ? "Antigravity · 模型额度示例" : "Antigravity · 桌面版 / CLI"
                info = "打开连接并选择桌面直读，在 Antigravity 中打开「设置 → 模型」。"
                #endif
                percent = 70
            case .codex:
                label = "Codex · 编程额度"
                info = "使用 ChatGPT 标志标识服务。ChatGPT 普通聊天额度目前不可用。"
                percent = 100
            case .deepseek:
                label = "DeepSeek · API 余额"
                info = "仅 CNY 按 ¥100 用户基准换算。非人民币不换汇，普通聊天额度目前不可用。"
                percent = 50
            default: preconditionFailure()
            }
            var row = UsageOrbReading(provider:p, source:label, timestamp:demo ? Date() : nil, percent:demo ? percent : nil)
            row.notes = [demo ? "合成数据 · 仅用于预览样式" : "未连接 · 点击下方按钮连接后自动刷新",info]
            if demo {
                let now = Date()
                switch p {
                case .gemini:
                    row.windows = [
                        .init(id: "gemini-5h", title: "5 小时", remainingPercent: 82, resetsAt: now.addingTimeInterval(3 * 3600 + 25 * 60)),
                        .init(id: "gemini-weekly", title: "每周", remainingPercent: 29, resetsAt: now.addingTimeInterval(2 * 86400 + 14 * 3600)),
                    ]
                case .antigravity:
                    row.windows = [
                        .init(id: "antigravity-quota-summary-gemini-5h", title: "Gemini · 5小时", remainingPercent: 74, resetsAt: now.addingTimeInterval(2 * 3600 + 10 * 60)),
                        .init(id: "antigravity-quota-summary-gemini-weekly", title: "Gemini · 每周", remainingPercent: 70, resetsAt: now.addingTimeInterval(21 * 3600 + 40 * 60)),
                        .init(id: "antigravity-quota-summary-3p-5h", title: "Claude/GPT · 5小时", remainingPercent: 100, resetsAt: nil),
                        .init(id: "antigravity-quota-summary-3p-weekly", title: "Claude/GPT · 每周", remainingPercent: 76, resetsAt: now.addingTimeInterval(40 * 3600)),
                    ]
                case .codex:
                    row.windows = [
                        .init(id: "session", title: "5 小时", remainingPercent: 100, resetsAt: now.addingTimeInterval(4 * 3600 + 50 * 60)),
                        .init(id: "weekly", title: "每周", remainingPercent: 100, resetsAt: now.addingTimeInterval(5 * 86400 + 6 * 3600)),
                    ]
                default: break
                }
                switch row.band {
                case .low: row.status = "低 · <30%"
                case .medium: row.status = "中 · 30–<70%"
                case .high: row.status = "高 · ≥70%"
                case .neutral: break
                }
                if p == .deepseek { row.walletLine = "余额 ¥50.00 CNY" }
            }
            return row
        }
    }
}
