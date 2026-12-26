# AI 模型额度桌面小组件（CodexBar Four Orbs Desktop）

一款运行在 macOS 桌面层的轻量级 AI 模型额度监控组件，贴合 macOS 原生桌面小组件外观与层级，实时展示 **Gemini（App 聊天）**、**Antigravity**、**Codex / ChatGPT（编程额度）** 与 **DeepSeek（API 余额）** 四项配额。

<p align="center">
  <img src="docs/desktop-widget.png" width="320" alt="2x2 桌面小组件" />
  &nbsp;&nbsp;
  <img src="docs/detail-popover.png" width="420" alt="点击展开实时配额详情卡片" />
</p>

## 核心特性

- **原生桌面层贴合**：取消菜单栏常驻条，直接固定在 macOS 系统桌面小组件同层级，支持任意拖动并自动记忆位置，不干扰日常窗口操作。
- **白天 / 夜间自动适配**：实时跟随 macOS 浅色 / 深色外观自动切换液态玻璃质感与高光描边，与系统自带日历、天气、电池小组件融为一体。
- **双布局 + 双图标样式**：右键菜单可随时切换 **2 × 2 方形小组件（164×164 pt）** 与 **1 × 4 横排宽条（344×96 pt）**，并支持在「原通知栏放大图标」与「四球光环样式」间切换。
- **平时极简，点击看详情**：桌面常驻仅显示四枚带颜色状态的图标与剩余百分比数字（绿 ≥70%、黄 30–70%、红 <30%）；反重力图标默认显示常用 Gemini 组的最低剩余值（右键菜单可切换为仅看 5 小时 / 仅看每周 / 全部四项最低 / Claude/GPT），单击任意图标展开详情悬浮卡片即可查看全部窗口进度条与重置倒计时。
- **Gemini 内置独立持久会话**：内置轻量 `WKWebView` 独立登录 Google 账号（等同于独立 Safari 登录态），不依赖 Chrome 且不受 Chrome DBSC 硬件密钥轮换影响；平时直接复用 WebKit Cookie 走高速接口（0 闲置内存/CPU），短期令牌过期时后台临时拉起隐藏 WebKit 自动续期并立刻释放。
- **可调实时刷新与息屏亮屏自动刷新**：默认每 **1 分钟** 自动刷新（右键菜单可切换 `30 秒 / 1 分钟 / 2 分钟 / 5 分钟`），并禁用后台 App Nap 定时器延迟；点击任意图标展开详情、切回桌面或息屏亮屏解锁时自动触发最新查询，网络未就绪时自动短间隔重试并保留最近有效值。
- **开机自启与无弹窗持久化**：手动凭据与续期缓存保存在仅当前用户可读写的 `0600` 本机私有文件（`~/Library/Application Support/CodexBarFourOrbs/credentials.json`），重启自动恢复且彻底避免自签名 App 反复弹出钥匙串密码框。

## 支持的模型与数据来源

| 模型 | 数据来源 | 说明 |
| --- | --- | --- |
| **Gemini** | 内置独立 WebKit 会话（推荐）/ 手动 Cookie | 在内置登录窗口登录一次 Google 账号即长期保活，独立于 Chrome 不受 DBSC 轮换影响，免全盘权限、零钥匙串弹窗 |
| **Antigravity** | 官方 `agy usage --json` CLI | 实时读取 Gemini 5h / 每周、Claude/GPT 5h / 每周四组配额 |
| **Codex / ChatGPT** | 本机 `~/.codex/auth.json` | 仅读取 OAuth 令牌请求 `chatgpt.com/backend-api/wham/usage` |
| **DeepSeek** | 手动填写 API Key | 请求 `api.deepseek.com/user/balance`，按 `¥100 = 100%` 用户基准换算百分比 |

## 快速安装（推荐直接下载 Release）

1. 前往本仓库右侧 [**Releases**](https://github.com/yin2752/zhongyi/releases) 下载最新的 `CodexBar-Four-Orbs-v5.9-macOS-arm64.zip`。
2. 解压后将 **`CodexBar Four Orbs.app`** 拖入 **`/Applications`（应用程序）** 文件夹。
3. 首次打开若提示来自未识别开发者，右键点击 App 选择「打开」，或在终端执行：
   ```bash
   xattr -dr com.apple.quarantine "/Applications/CodexBar Four Orbs.app"
   open -a "/Applications/CodexBar Four Orbs.app"
   ```
4. **开启开机自启**：在「系统设置 → 通用 → 登录项与扩展」中添加 `CodexBar Four Orbs.app`。

## Gemini 额度配置说明

点击桌面组件左上角的 **Gemini 图标** 打开详情卡片，提供两种方式：

- **方式一：内置窗口登录（推荐 · 长期独立保活，免权限、零弹窗）**
  - 点击 Gemini 详情卡片里的蓝色按钮 **「内置窗口登录 Gemini（推荐 · 长期保活）」**（或点「更新/切换」→「内置窗口登录 Gemini」）。
  - 在弹出的内置窗口里登录一次 Google 账号，看到 `gemini.google.com/usage` 用量页面后会自动识别并关闭窗口。
  - 登录态独立保存在 App 自身的 WebKit 容器中，不依赖 Chrome、不需要完全磁盘访问权限、不弹钥匙串密码，关机重启与后续升级均自动保留；隔夜令牌过期时会在后台自动自愈续期。
- **方式二：手动粘贴 Cookie（备选）**
  - 在 Chrome 打开 `gemini.google.com/usage` → `⌘+Option+I` → **Network** → 选 **`Doc`** → `⌘+R` 刷新 → 点 `usage` → 复制 `Request Headers` 中的 `cookie:` 值粘贴保存（注意：Chrome 159 会定期用硬件密钥轮换令牌，手动复制的 Cookie 较容易在 1~2 小时后被 Chrome 顶掉，建议优先使用方式一）。

## 从源码编译打包

环境要求：macOS 14+（推荐 macOS 26/27 体验完整液态玻璃效果）、Apple Silicon、Swift 6.2+（Xcode 或 Command Line Tools）。

```bash
git clone https://github.com/yin2752/zhongyi.git
cd zhongyi
chmod +x scripts/package-app.sh
./scripts/package-app.sh release
```

打包产物将生成在 `dist/CodexBar Four Orbs.app` 及 `dist/CodexBar-Four-Orbs-v5.9-macOS-arm64.zip`。

## 扩展更多 AI 模型

核心扩展入口如下，按现有 4 项结构增加枚举与抓取器即可：
- 模型枚举与图标资源：[UsageOrbViews.swift](Sources/CodexBar/StatusItem/UsageOrbViews.swift) / [UsageOrbReading.swift](Sources/CodexBar/StatusItem/UsageOrbReading.swift)
- 数据抓取与认证：[OrbSources.swift](Sources/CodexBar/FourOrbs/OrbSources.swift) / [OrbConnections.swift](Sources/CodexBar/FourOrbs/OrbConnections.swift)
- 桌面布局与网格点击：[FourOrbController.swift](Sources/CodexBar/FourOrbs/FourOrbController.swift)

## 致谢与许可

本项目基于 [CodexBar](https://github.com/steipete/CodexBar)（MIT License）二次定制开发，采用 [MIT License](LICENSE) 开源。
