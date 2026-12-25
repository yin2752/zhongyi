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
- **Gemini Chrome 自动续期与秒刷新**：Chrome 模式下缓存 Google 返回的 `Set-Cookie` 续期结果并在短期令牌过期时自动尝试 `RotateCookies` 保活；监听 Chrome 启动与切换事件，打开 Chrome 后自动秒刷新 Gemini 额度，并在需要时提供一键跳转 Chrome 用量页恢复按钮。
- **可调实时刷新与息屏亮屏自动刷新**：默认每 **1 分钟** 自动刷新（右键菜单可切换 `30 秒 / 1 分钟 / 2 分钟 / 5 分钟`），并禁用后台 App Nap 定时器延迟；点击任意图标展开详情、切回桌面或息屏亮屏解锁时自动触发最新查询，网络未就绪时自动短间隔重试并保留最近有效值。
- **开机自启与无弹窗持久化**：手动凭据与续期缓存保存在仅当前用户可读写的 `0600` 本机私有文件（`~/Library/Application Support/CodexBarFourOrbs/credentials.json`），重启自动恢复且彻底避免自签名 App 反复弹出钥匙串密码框。

## 支持的模型与数据来源

| 模型 | 数据来源 | 说明 |
| --- | --- | --- |
| **Gemini** | Chrome 自动同步 / 手动 Cookie | 读取 `gemini.google.com/usage` 的 5 小时与每周剩余额度；支持 Set-Cookie 自动续期 |
| **Antigravity** | 官方 `agy usage --json` CLI | 实时读取 Gemini 5h / 每周、Claude/GPT 5h / 每周四组配额 |
| **Codex / ChatGPT** | 本机 `~/.codex/auth.json` | 仅读取 OAuth 令牌请求 `chatgpt.com/backend-api/wham/usage` |
| **DeepSeek** | 手动填写 API Key | 请求 `api.deepseek.com/user/balance`，按 `¥100 = 100%` 用户基准换算百分比 |

## 快速安装（推荐直接下载 Release）

1. 前往本仓库右侧 [**Releases**](https://github.com/yin2752/zhongyi/releases) 下载最新的 `CodexBar-Four-Orbs-v5.8-macOS-arm64.zip`。
2. 解压后将 **`CodexBar Four Orbs.app`** 拖入 **`/Applications`（应用程序）** 文件夹。
3. 首次打开若提示来自未识别开发者，右键点击 App 选择「打开」，或在终端执行：
   ```bash
   xattr -dr com.apple.quarantine "/Applications/CodexBar Four Orbs.app"
   open -a "/Applications/CodexBar Four Orbs.app"
   ```
4. **开启开机自启**：在「系统设置 → 通用 → 登录项与扩展」中添加 `CodexBar Four Orbs.app`。

## Gemini 额度配置说明

点击桌面组件左上角的 **Gemini 图标** 打开详情卡片，提供两种方式：

- **方式一：从 Chrome 自动同步（推荐）**
  - 先确保 Chrome 中已登录 [gemini.google.com/usage](https://gemini.google.com/usage)。
  - macOS 26/27 对 Chrome 数据目录有系统隐私保护：点击详情卡片里的 **「打开完全磁盘访问权限设置」**，将 `CodexBar Four Orbs.app` 加入并开启「完全磁盘访问权限」后重开组件。
  - 若系统弹出访问 **「Chrome Safe Storage」** 的钥匙串确认，点一次 **「始终允许」** 即可长期自动刷新。
- **方式二：手动粘贴 Cookie（无需全盘权限）**
  - 在 Chrome 打开 `gemini.google.com/usage` → `⌘+Option+I` → **Network** → 选 **`All`** → `⌘+R` 刷新 → 搜索 **`executeQuery`** → 复制请求头中的 `Cookie:` 值。
  - 点组件里 Gemini 详情卡片的 **「更新/切换」** 粘贴保存即可。

## 从源码编译打包

环境要求：macOS 14+（推荐 macOS 26/27 体验完整液态玻璃效果）、Apple Silicon、Swift 6.2+（Xcode 或 Command Line Tools）。

```bash
git clone https://github.com/yin2752/zhongyi.git
cd zhongyi
chmod +x scripts/package-app.sh
./scripts/package-app.sh release
```

打包产物将生成在 `dist/CodexBar Four Orbs.app` 及 `dist/CodexBar-Four-Orbs-v5.8-macOS-arm64.zip`。

## 扩展更多 AI 模型

核心扩展入口如下，按现有 4 项结构增加枚举与抓取器即可：
- 模型枚举与图标资源：[UsageOrbViews.swift](Sources/CodexBar/StatusItem/UsageOrbViews.swift) / [UsageOrbReading.swift](Sources/CodexBar/StatusItem/UsageOrbReading.swift)
- 数据抓取与认证：[OrbSources.swift](Sources/CodexBar/FourOrbs/OrbSources.swift) / [OrbConnections.swift](Sources/CodexBar/FourOrbs/OrbConnections.swift)
- 桌面布局与网格点击：[FourOrbController.swift](Sources/CodexBar/FourOrbs/FourOrbController.swift)

## 致谢与许可

本项目基于 [CodexBar](https://github.com/steipete/CodexBar)（MIT License）二次定制开发，采用 [MIT License](LICENSE) 开源。
