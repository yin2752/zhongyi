import AppKit
import CodexBarCore
import SwiftUI

extension UsageOrbReading {
    var displayTitle: String {
        switch self.provider {
        case .codex: "ChatGPT · Codex"
        default: self.name
        }
    }

    var refreshLabel: String {
        if source == OrbCockpit.title(true) { return "切换合成响应" }
        if source == OrbCockpit.title(false) { return "读取本机额度" }
        if provider == .antigravity && source.contains("statusLine") { return "重读本地快照" }
        return source.contains("桌面直读") ? "重新读取模型页" : "立即刷新"
    }

    var timeLabel: String {
        if source == OrbCockpit.title(true) { return "合成时间" }
        if source == OrbCockpit.title(false) { return "本地读取" }
        if provider == .antigravity && source.contains("statusLine") { return "快照采集" }
        return source.contains("桌面直读") ? "页面读取" : "更新"
    }

    var tint: Color {
        Self.ringColor(for: self.band)
    }

    static func ringColor(for band: Band) -> Color {
        switch band {
        case .low: Color(red: 1.0, green: 0.34, blue: 0.32)
        case .medium: Color(red: 0.99, green: 0.80, blue: 0.16)
        case .high: Color(red: 0.22, green: 0.84, blue: 0.42)
        case .neutral: Color.white.opacity(0.68)
        }
    }

    var subtitle: String {
        switch self.provider {
        case .gemini: "App 聊天"
        case .antigravity:
            if source == OrbCockpit.title(true) { "合成示例" }
            else if source == OrbCockpit.title(false) { "本地服务" }
            else if source.contains("桌面直读") { "桌面直读" }
            else if source.contains("桌面截图") { "截图剩余" }
            else if source.contains("桌面版") { "桌面版 / CLI" }
            else if source.contains("statusLine") { "statusLine" }
            else { source.contains("CLI") ? "agy CLI" : "模型额度" }
        case .codex: "编程额度"
        case .deepseek: "API 余额"
        default: ""
        }
    }

    var summary: String { "\(self.name) · \(self.subtitle) \(self.value) · \(self.status)" }
}

@MainActor
enum OrbIconAssets {
    private static var cache: [String: NSImage] = [:]

    private static let resourceBundle: Bundle = {
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            return Bundle.module
        }
        if let bundleURL = Bundle.main.url(forResource: "CodexBar_CodexBar", withExtension: "bundle"),
           let bundle = Bundle(url: bundleURL)
        {
            return bundle
        }
        return Bundle.main
    }()

    static func highResImage(for provider: UsageProvider, color: Bool) -> NSImage? {
        let key = "\(provider.rawValue)-\(color)"
        if let cached = self.cache[key] { return cached }
        let bundle = self.resourceBundle
        let image: NSImage?
        if color && provider == .antigravity,
           let url = bundle.url(forResource: "Brand-ProviderIcon-antigravity", withExtension: "png")
               ?? Bundle.main.url(forResource: "Brand-ProviderIcon-antigravity", withExtension: "png"),
           let png = NSImage(contentsOf: url)
        {
            png.isTemplate = false
            image = png
        } else {
            let baseName = ProviderDescriptorRegistry.descriptor(for: provider).branding.iconResourceName
            if let url = bundle.url(forResource: baseName, withExtension: "svg")
                ?? Bundle.main.url(forResource: baseName, withExtension: "svg"),
               let svg = NSImage(contentsOf: url)
            {
                let natural = svg.size
                if natural.width > 0, natural.height > 0 {
                    let scale = 128.0 / max(natural.width, natural.height)
                    svg.size = NSSize(width: natural.width * scale, height: natural.height * scale)
                } else {
                    svg.size = NSSize(width: 128, height: 128)
                }
                svg.isTemplate = true
                image = svg
            } else {
                image = ProviderBrandIcon.image(
                    for: provider,
                    style: color && provider == .antigravity ? .brand : .monochrome)
            }
        }
        if let image { self.cache[key] = image }
        return image
    }
}

struct OrbBrand: View {
    let provider: UsageProvider
    let size: CGFloat
    var color = false
    var tintOverride: Color? = nil

    var body: some View {
        Group {
            if let logo = OrbIconAssets.highResImage(for: self.provider, color: self.color) {
                let mark = Image(nsImage: logo).resizable().scaledToFit()
                if let tintOverride {
                    tintOverride.mask(mark)
                } else if self.color && self.provider == .gemini {
                    LinearGradient(
                        colors: [.red, .orange, .green, .cyan, .blue, .indigo],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing)
                        .mask(mark)
                } else if self.color && self.provider == .deepseek {
                    Color(red: 0.24, green: 0.53, blue: 1).mask(mark)
                } else {
                    mark
                }
            } else {
                Text(self.provider == .codex ? "GPT" : String(self.provider.rawValue.prefix(1)).uppercased())
                    .font(.system(size: self.size * 0.47, weight: .bold))
                    .foregroundStyle(self.tintOverride ?? Color.primary)
            }
        }
        .frame(width: self.size, height: self.size)
        .accessibilityHidden(true)
    }
}

// MARK: - Desktop Widget Configuration

enum DesktopWidgetLayout: String, CaseIterable {
    case grid2x2
    case row1x4

    /// Exact visible card size matching native macOS small (164x164) and medium-width (344pt) desktop widgets.
    var cardSize: NSSize {
        switch self {
        case .grid2x2: NSSize(width: 164, height: 164)
        case .row1x4: NSSize(width: 344, height: 96)
        }
    }

    /// Transparent outer window margin (matches native 180x180 window around 164x164 card).
    static let windowInset: CGFloat = 8
    static let cornerRadius: CGFloat = 26

    var windowSize: NSSize {
        NSSize(
            width: self.cardSize.width + Self.windowInset * 2,
            height: self.cardSize.height + Self.windowInset * 2)
    }

    var title: String {
        switch self {
        case .grid2x2: "2 × 2 双排（方形小组件）"
        case .row1x4: "1 × 4 横排（宽条小组件）"
        }
    }
}

enum DesktopWidgetIconStyle: String, CaseIterable {
    case statusLogo   // Original notification-bar icon enlarged: status-tinted brand logo + centered black pill number
    case classicOrb   // Original Four Orbs popover sphere: tinted orb + thin ring + centered % + top logo badge

    var title: String {
        switch self {
        case .statusLogo: "原通知栏图标（放大）"
        case .classicOrb: "原四球光环样式"
        }
    }
}

enum DesktopRefreshInterval: Int, CaseIterable {
    case sec30 = 30
    case min1 = 60
    case min2 = 120
    case min5 = 300

    var seconds: TimeInterval { TimeInterval(self.rawValue) }

    var menuTitle: String {
        switch self {
        case .sec30: "每 30 秒（实时）"
        case .min1: "每 1 分钟（推荐）"
        case .min2: "每 2 分钟"
        case .min5: "每 5 分钟（省流）"
        }
    }

    var footerLabel: String {
        switch self {
        case .sec30: "每 30 秒自动刷新"
        case .min1: "每 1 分钟自动刷新"
        case .min2: "每 2 分钟自动刷新"
        case .min5: "每 5 分钟自动刷新"
        }
    }

    static func closest(to seconds: TimeInterval) -> Self {
        Self.allCases.min { abs($0.seconds - seconds) < abs($1.seconds - seconds) } ?? .min1
    }
}

// MARK: - Desktop Widget View (2x2 & 1x4)

struct DesktopOrbWidgetView: View {
    let readings: [UsageOrbReading]
    let layout: DesktopWidgetLayout
    let iconStyle: DesktopWidgetIconStyle
    let selected: UsageProvider?
    let hovered: UsageProvider?
    let pending: Set<UsageProvider>
    let showingDemo: Bool
    let onHoverChange: (UsageProvider?) -> Void

    var body: some View {
        let cardSize = self.layout.cardSize
        ZStack {
            Group {
                if self.layout == .grid2x2 {
                    VStack(spacing: 8) {
                        ForEach(0..<2, id: \.self) { row in
                            HStack(spacing: 8) {
                                ForEach(0..<2, id: \.self) { col in
                                    let index = row * 2 + col
                                    if index < self.readings.count {
                                        self.cell(self.readings[index], cellSize: CGSize(width: 66, height: 66))
                                    }
                                }
                            }
                        }
                    }
                    .padding(12)
                } else {
                    HStack(spacing: 8) {
                        ForEach(self.readings.prefix(4), id: \.provider) { reading in
                            self.cell(reading, cellSize: CGSize(width: 74, height: 74))
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 11)
                }
            }

            if self.showingDemo {
                Text("演示")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.78))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Color.black.opacity(0.35), in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: cardSize.width, height: cardSize.height)
        .background(Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: DesktopWidgetLayout.cornerRadius, style: .continuous))
    }

    @ViewBuilder
    private func cell(_ reading: UsageOrbReading, cellSize: CGSize) -> some View {
        let isSelected = self.selected == reading.provider
        let isHovered = self.hovered == reading.provider
        let isPending = self.pending.contains(reading.provider)

        Group {
            switch self.iconStyle {
            case .statusLogo:
                self.enlargedStatusIcon(reading, cellSize: cellSize, isPending: isPending)
            case .classicOrb:
                self.classicOrbIcon(reading, cellSize: cellSize)
            }
        }
        .frame(width: cellSize.width, height: cellSize.height)
        .background(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(Color.white.opacity(isSelected ? 0.14 : (isHovered ? 0.08 : 0))))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Color.white.opacity(isSelected ? 0.24 : 0), lineWidth: 0.8))
        .contentShape(Rectangle())
        .onHover { hovering in
            self.onHoverChange(hovering ? reading.provider : (self.hovered == reading.provider ? nil : self.hovered))
        }
        .accessibilityLabel(reading.summary)
    }

    /// Faithfully enlarged version of the original notification-bar (OrbStatusStrip) icon:
    /// Brand silhouette colored by quota status + bold white number in a centered black pill.
    private func enlargedStatusIcon(_ reading: UsageOrbReading, cellSize: CGSize, isPending: Bool) -> some View {
        let isRow = self.layout == .row1x4
        let baseSize: CGFloat = isRow ? 62 : 56
        let iconSize: CGFloat = reading.provider == .deepseek ? baseSize - 3 : baseSize
        let pillText = reading.compact
        let fontSize: CGFloat = {
            if isRow {
                return pillText.count > 3 ? 11.5 : (pillText.count == 3 ? 13 : 14)
            }
            return pillText.count > 3 ? 10.5 : (pillText.count == 3 ? 12 : 13)
        }()
        let pillHeight: CGFloat = isRow ? 19 : 17.5

        return ZStack(alignment: .center) {
            OrbBrand(
                provider: reading.provider,
                size: iconSize,
                color: false,
                tintOverride: reading.band == .neutral ? Color.white : reading.tint)
                .opacity(reading.band == .neutral ? (isPending ? 0.85 : 0.68) : 0.98)

            Text(pillText)
                .font(.system(size: fontSize, weight: .bold, design: .rounded))
                .monospacedDigit()
                .fixedSize()
                .foregroundStyle(Color.white)
                .padding(.horizontal, pillText.count >= 3 ? 4.5 : 5)
                .frame(minWidth: isRow ? 24 : 21, minHeight: pillHeight, maxHeight: pillHeight)
                .background(Color.black.opacity(0.88), in: Capsule())
        }
    }

    /// Faithfully scaled version of the original Four Orbs expanded-panel orb:
    /// Tinted translucent sphere + 3pt progress ring + centered % and dash + top circular brand badge.
    private func classicOrbIcon(_ reading: UsageOrbReading, cellSize: CGSize) -> some View {
        let isRow = self.layout == .row1x4
        let diameter: CGFloat = isRow ? 58 : 52
        let badgeSize: CGFloat = isRow ? 24 : 21
        let logoSize: CGFloat = reading.provider == .antigravity ? badgeSize : badgeSize - 4
        let topPad: CGFloat = isRow ? 10 : 9

        return ZStack {
            Circle().fill(Color.white.opacity(0.08))
            Circle().fill(
                LinearGradient(
                    colors: [reading.tint.opacity(reading.band == .neutral ? 0.08 : 0.24), .clear],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing))
            Circle().strokeBorder(Color.white.opacity(0.20), lineWidth: 2)
            if let percent = reading.percent {
                let fraction = percent > 0 ? max(0.02, min(1.0, percent / 100.0)) : 0
                Circle()
                    .trim(from: 0, to: CGFloat(fraction))
                    .stroke(reading.tint, style: StrokeStyle(lineWidth: 2.8, lineCap: .round))
                    .padding(1.2)
                    .rotationEffect(.degrees(-90))
            }
            Text(reading.compactWidgetPercent)
                .font(.system(size: isRow ? 14.5 : 13, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(reading.percent == nil ? 0.55 : 0.96))
                .minimumScaleFactor(0.65)
                .lineLimit(1)
                .frame(width: diameter - 8)
            if reading.band != .neutral {
                Capsule()
                    .fill(reading.tint)
                    .frame(width: 11, height: 2.5)
                    .offset(y: isRow ? 15 : 13)
            }
            OrbBrand(
                provider: reading.provider,
                size: logoSize,
                color: true,
                tintOverride: reading.provider == .codex ? Color.white.opacity(0.95) : nil)
                .frame(width: badgeSize, height: badgeSize)
                .background(Color(red: 0.11, green: 0.13, blue: 0.16), in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6))
                .offset(y: -(diameter / 2))
        }
        .frame(width: diameter, height: diameter)
        .padding(.top, topPad)
    }
}

// MARK: - Click-to-Open Detail Popover View

struct DesktopOrbDetailView: View {
    static let width: CGFloat = 308
    static let cornerRadius: CGFloat = 22

    let reading: UsageOrbReading
    let isConnected: Bool
    let isPending: Bool
    let showingDemo: Bool
    let refreshIntervalLabel: String
    let onRefresh: () -> Void
    let onConnect: () -> Void
    let onReconfigure: (() -> Void)?
    let onOpenWebViewLogin: (() -> Void)?
    let onOpenDiskAccess: (() -> Void)?
    let onOpenGeminiInChrome: (() -> Void)?
    let onDisconnect: () -> Void
    let onClose: () -> Void

    var body: some View {
        let now = Date()
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.10))
                    OrbBrand(
                        provider: self.reading.provider,
                        size: self.reading.provider == .antigravity ? 28 : 24,
                        color: true,
                        tintOverride: self.reading.provider == .codex ? Color.white.opacity(0.95) : nil)
                }
                .frame(width: 40, height: 40)

                VStack(alignment: .leading, spacing: 2) {
                    Text(self.reading.displayTitle)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.96))
                        .lineLimit(1)
                    Text(self.reading.source)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.58))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Text(self.reading.value)
                    .font(.system(size: 19, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(self.reading.band == .neutral ? Color.white.opacity(0.55) : self.reading.tint)

                Button(action: self.onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .buttonStyle(.plain)
                .help("收起详情")
            }

            Divider()
                .overlay(Color.white.opacity(0.12))

            if !self.reading.windows.isEmpty {
                VStack(spacing: 10) {
                    ForEach(self.reading.windows) { window in
                        self.windowRow(window, now: now)
                    }
                }
            } else if let wallet = self.reading.walletLine {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(wallet)
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.95))
                        Spacer()
                        Text(self.reading.status)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(self.reading.band == .neutral ? Color.white.opacity(0.55) : self.reading.tint)
                    }
                    if let percent = self.reading.percent {
                        self.progressBar(percent: percent, color: self.reading.tint)
                    }
                    Text("¥100 = 100% 为用户基准，非官方配额")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.54))
                }
                .padding(10)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        if self.isPending {
                            ProgressView()
                                .controlSize(.small)
                                .colorScheme(.dark)
                        }
                        Text(self.isPending ? "正在读取实时额度…" : self.reading.status)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                    }
                    ForEach(Array(self.reading.notes.prefix(3).enumerated()), id: \.offset) { _, note in
                        Text(note)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.62))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if let date = self.reading.timestamp {
                        Text("\(self.reading.timeLabel) \(date.formatted(date: .omitted, time: .standard))")
                            .monospacedDigit()
                    } else {
                        Text(self.reading.status)
                    }
                    Spacer()
                    if self.showingDemo {
                        Text("演示模式")
                            .foregroundStyle(Color.yellow.opacity(0.88))
                    } else if self.isConnected {
                        Text(self.refreshIntervalLabel)
                    }
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.50))

                if self.reading.provider == .codex {
                    Text("ChatGPT 普通聊天额度目前不可用")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.44))
                } else if self.reading.provider == .deepseek {
                    Text("DeepSeek 普通聊天额度目前不可用")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.44))
                }
            }

            if !self.showingDemo {
                VStack(spacing: 7) {
                    if let onOpenWebViewLogin = self.onOpenWebViewLogin {
                        Button(action: onOpenWebViewLogin) {
                            HStack(spacing: 6) {
                                Image(systemName: "person.badge.key.fill")
                                    .font(.system(size: 11.5, weight: .semibold))
                                Text("内置窗口登录 Gemini（推荐 · 长期保活）")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6.5)
                            .background(Color.accentColor.opacity(0.82), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    } else if let onOpenDiskAccess = self.onOpenDiskAccess {
                        Button(action: onOpenDiskAccess) {
                            HStack(spacing: 6) {
                                Image(systemName: "lock.shield")
                                    .font(.system(size: 11.5, weight: .semibold))
                                Text("打开完全磁盘访问权限设置")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6.5)
                            .background(Color.accentColor.opacity(0.75), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    } else if let onOpenGeminiInChrome = self.onOpenGeminiInChrome {
                        Button(action: onOpenGeminiInChrome) {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.up.right.square")
                                    .font(.system(size: 11.5, weight: .semibold))
                                Text("在 Chrome 打开 Gemini 用量页")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6.5)
                            .background(Color.accentColor.opacity(0.75), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    HStack(spacing: 8) {
                        if self.isConnected {
                            Button(action: self.onRefresh) {
                                HStack(spacing: 5) {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 11, weight: .semibold))
                                    Text(self.isPending ? "刷新中…" : self.reading.refreshLabel)
                                        .font(.system(size: 12, weight: .medium))
                                }
                                .foregroundStyle(.white.opacity(self.isPending ? 0.45 : 0.94))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.white.opacity(0.14), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(self.isPending)

                            if let onReconfigure {
                                Button(action: onReconfigure) {
                                    Text(self.reading.provider == .gemini ? "更新/切换" : "更换 Key")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.86))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(Color.white.opacity(0.10), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }

                            Spacer()

                            Button(action: self.onDisconnect) {
                                Text("断开")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Color(red: 1.0, green: 0.46, blue: 0.44))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Color.red.opacity(0.16), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        } else {
                            Button(action: self.onConnect) {
                                HStack(spacing: 6) {
                                    Image(systemName: "link")
                                        .font(.system(size: 11.5, weight: .semibold))
                                    Text("连接 \(self.reading.displayTitle)")
                                        .font(.system(size: 12.5, weight: .semibold))
                                }
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(Color.white.opacity(0.20), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(width: Self.width, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
    }

    private func windowRow(_ window: UsageOrbReading.QuotaWindow, now: Date) -> some View {
        let color = UsageOrbReading.ringColor(for: window.band)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(window.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.94))
                    .lineLimit(1)

                Spacer(minLength: 4)

                if let reset = window.resetsAt {
                    Text(UsageOrbReading.resetCountdown(to: reset, from: now))
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.58))
                }

                Text(window.formattedPercent)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(color)
            }

            self.progressBar(percent: window.remainingPercent, color: color)

            if let reset = window.resetsAt {
                Text("重置于 " + reset.formatted(.dateTime.month().day().hour().minute()))
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.45))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func progressBar(percent: Double, color: Color) -> some View {
        GeometryReader { proxy in
            let clamped = max(0, min(1, percent / 100.0))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.14))
                Capsule()
                    .fill(color)
                    .frame(width: max(clamped > 0 ? 5 : 0, proxy.size.width * CGFloat(clamped)))
            }
        }
        .frame(height: 5.5)
    }
}

// MARK: - Legacy Views (Retained for UsageOrbController compatibility)

struct OrbStatusStrip: View {
    static let width: CGFloat = 96
    @Environment(\.colorScheme) private var scheme
    private func ink(_ row: UsageOrbReading) -> Color {
        guard scheme == .light else { return row.tint }
        switch row.band {
        case .medium: return Color(red: 0.82, green: 0.55, blue: 0)
        case .high: return Color(red: 0.04, green: 0.61, blue: 0.24)
        default: return row.tint
        }
    }
    let readings: [UsageOrbReading]
    let collapsed: Bool
    var body: some View {
        if collapsed {
            VStack(spacing: 0) {
                ForEach(0..<2, id: \.self) { index in
                    HStack(spacing: 1) {
                        ForEach(readings.dropFirst(index * 2).prefix(2), id: \.provider) { row in
                            OrbBrand(provider: row.provider, size: 10)
                                .foregroundStyle(row.band == .neutral ? Color.primary : ink(row))
                        }
                    }
                }
            }
        } else {
            HStack(spacing: 2) {
                ForEach(readings, id: \.provider) { row in
                    let outline = scheme == .dark ? Color.black : Color.white
                    ZStack(alignment: .center) {
                        OrbBrand(provider: row.provider, size: row.provider == .deepseek ? 21 : 24)
                            .foregroundStyle(row.band == .neutral ? Color.primary : ink(row))
                            .opacity(row.band == .neutral ? 0.68 : 0.98)
                        Text(row.compact)
                            .font(.system(size: row.compact.count > 3 ? 7 : (row.compact.count == 3 ? 8.5 : 9.5), weight: .bold, design: .rounded))
                            .monospacedDigit().fixedSize()
                            .foregroundStyle(scheme == .dark ? Color.white : Color.black)
                            .padding(.horizontal, 1)
                            .frame(height: 9)
                            .background(outline.opacity(0.90), in: Capsule())
                            .frame(width: 22, height: 20)
                    }
                    .frame(width: 22, height: 20)
                    .accessibilityLabel(row.summary)
                }
            }
        }
    }
}

@MainActor enum OrbDragHandle {
    final class Handle: NSView {
        var move: ((NSPoint) -> Void)?
        private var offset = NSPoint.zero
        var pointer: () -> NSPoint = { NSEvent.mouseLocation }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { self.addCursorRect(self.bounds, cursor: .openHand) }
        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            let mouse = pointer()
            self.offset = NSPoint(x: mouse.x - window.frame.minX, y: mouse.y - window.frame.minY)
        }

        override func mouseDragged(with event: NSEvent) {
            let mouse = pointer()
            self.move?(NSPoint(x: mouse.x - self.offset.x, y: mouse.y - self.offset.y))
        }
    }

    @discardableResult
    static func install(on glass: NSView, move: @escaping (NSPoint) -> Void) -> Handle {
        let grip = Handle()
        grip.move = move
        grip.translatesAutoresizingMaskIntoConstraints = false
        glass.addSubview(grip)
        NSLayoutConstraint.activate([
            grip.leadingAnchor.constraint(equalTo: glass.leadingAnchor, constant: 8),
            grip.trailingAnchor.constraint(equalTo: glass.trailingAnchor, constant: -8),
            grip.topAnchor.constraint(equalTo: glass.topAnchor),
            grip.heightAnchor.constraint(equalToConstant: 38),
        ])
        return grip
    }
}

struct UsageOrbPanelView: View {
    let readings: [UsageOrbReading]
    let selected: UsageProvider?
    var banner: String = ""
    var showingDemo = false
    var switchMode: (() -> Void)? = nil
    var enabled: Set<UsageProvider> = []
    var pending: Set<UsageProvider> = []
    var connection: ((UsageProvider, Bool) -> Void)?
    var refresh: ((UsageProvider) -> Void)?
    var openModels: (() -> Void)? = nil
    let select: (UsageProvider) -> Void
    let close: () -> Void
    let move: (NSPoint) -> Void

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 7) {
                Capsule().fill(.secondary).frame(width: 40, height: 4)
                Text("拖动窗口").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 28)
            .background(.primary.opacity(0.05), in: Capsule())

            HStack {
                Text(banner).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                if let switchMode {
                    Button(showingDemo ? "结束演示" : "合成演示", action: switchMode)
                        .buttonStyle(.plain).font(.system(size: 11))
                }
                Button(action: self.close) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 16))
                }.buttonStyle(.plain).help("收起")
            }
            HStack(alignment: .top, spacing: 4) {
                ForEach(self.readings, id: \.provider) { reading in
                    Button { self.select(reading.provider) } label: {
                        self.orb(reading)
                    }
                    .buttonStyle(.plain)
                    .help(reading.summary + "\n点击查看来源和详情")
                    .accessibilityLabel(reading.summary)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(.white.opacity(0.2)))
    }

    private func orb(_ reading: UsageOrbReading) -> some View {
        VStack(spacing: 3) {
            ZStack {
                Circle().fill(.thinMaterial)
                Circle().strokeBorder(.primary.opacity(0.20), lineWidth: 2.5)
                if let percent = reading.percent {
                    Circle().trim(from: 0, to: CGFloat(min(percent, 100) / 100))
                        .stroke(reading.tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .padding(1.5).rotationEffect(.degrees(-90))
                }
                Text(reading.value)
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .monospacedDigit().minimumScaleFactor(0.60).lineLimit(1)
                    .frame(width: 58)
                OrbBrand(provider: reading.provider, size: reading.provider == .antigravity ? 32 : 26, color: true)
                    .frame(width: 32, height: 32)
                    .background(Color(nsColor: .windowBackgroundColor), in: Circle())
                    .overlay(Circle().strokeBorder(.primary.opacity(0.13), lineWidth: 0.6))
                    .offset(y: -32)
            }
            .frame(width: 68, height: 68).padding(.top, 14)
            Text(reading.provider == .codex ? "ChatGPT" : reading.name)
                .font(.system(size: 11.5, weight: .semibold))
        }
        .font(.system(size: 10))
        .frame(width: 80)
        .padding(.vertical, 3)
    }
}
