import AppKit
import CodexBarCore
import SwiftUI

@MainActor
private final class DesktopWidgetHostView: NSHostingView<DesktopOrbWidgetView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
private final class DesktopDetailHostView: NSHostingView<DesktopOrbDetailView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Transparent root container hosting a rounded native glass card with clean shadow margin and zero corner bleed.
@MainActor
private final class NativeGlassCardContainer: NSView {
    private let inset: CGFloat
    private let cornerRadius: CGFloat
    private let adaptsToSystemAppearance: Bool
    private let solidTintAlpha: CGFloat
    private let glassView: NSView
    private let contentHost: NSView
    private let burnView: NSView?
    private let lightRimView: NSView?
    private let lightRimGradient: CAGradientLayer?
    private let lightRimMask: CAShapeLayer?
    private var embeddedView: NSView?

    /// When `adaptsToSystemAppearance` is true, automatically matches native macOS 27 desktop widgets in both
    /// Light Mode (`colorBurnBlendMode` + Liquid Glass specular rim) and Dark Mode (`linearBurnBlendMode`).
    /// When false, uses a deep dark translucent glass suited for floating detail popovers.
    init(
        frame: NSRect,
        inset: CGFloat,
        cornerRadius: CGFloat,
        adaptsToSystemAppearance: Bool = true,
        isDarkMode: Bool = true,
        solidTintAlpha: CGFloat = 0.78)
    {
        self.inset = inset
        self.cornerRadius = cornerRadius
        self.adaptsToSystemAppearance = adaptsToSystemAppearance
        self.solidTintAlpha = solidTintAlpha
        let cardRect = frame.insetBy(dx: inset, dy: inset)
        self.glassView = Self.makeGlassView(
            frame: cardRect,
            cornerRadius: cornerRadius,
            adaptsToSystemAppearance: adaptsToSystemAppearance,
            isDarkMode: isDarkMode,
            solidTintAlpha: solidTintAlpha)

        let wrapper = NSView(frame: NSRect(origin: .zero, size: cardRect.size))
        wrapper.wantsLayer = true
        wrapper.layer?.backgroundColor = NSColor.clear.cgColor
        wrapper.layer?.cornerRadius = cornerRadius
        wrapper.layer?.cornerCurve = .continuous
        wrapper.layer?.masksToBounds = true
        self.contentHost = wrapper

        if adaptsToSystemAppearance {
            let burn = NSView(frame: wrapper.bounds)
            burn.autoresizingMask = [.width, .height]
            burn.wantsLayer = true
            burn.layer?.cornerRadius = cornerRadius
            burn.layer?.cornerCurve = .continuous
            burn.layer?.masksToBounds = true
            wrapper.addSubview(burn)
            self.burnView = burn

            let rimView = NSView(frame: wrapper.bounds)
            rimView.autoresizingMask = [.width, .height]
            rimView.wantsLayer = true
            let grad = CAGradientLayer()
            grad.frame = wrapper.bounds
            grad.colors = [
                NSColor(white: 1.0, alpha: 0.34).cgColor,
                NSColor(white: 1.0, alpha: 0.06).cgColor,
                NSColor(white: 1.0, alpha: 0.06).cgColor,
                NSColor(white: 1.0, alpha: 0.24).cgColor,
            ]
            grad.locations = [0.0, 0.22, 0.78, 1.0]
            grad.startPoint = CGPoint(x: 0.5, y: 1.0)
            grad.endPoint = CGPoint(x: 0.5, y: 0.0)
            let mask = CAShapeLayer()
            mask.fillColor = nil
            mask.strokeColor = NSColor.white.cgColor
            mask.lineWidth = 1.25
            grad.mask = mask
            rimView.layer?.addSublayer(grad)
            rimView.layer?.compositingFilter = "plusLighter"
            wrapper.addSubview(rimView)
            self.lightRimView = rimView
            self.lightRimGradient = grad
            self.lightRimMask = mask
        } else {
            self.burnView = nil
            self.lightRimView = nil
            self.lightRimGradient = nil
            self.lightRimMask = nil
        }

        super.init(frame: frame)
        self.wantsLayer = true
        self.layer?.backgroundColor = NSColor.clear.cgColor

        if #available(macOS 26.0, *), let liquid = self.glassView as? NSGlassEffectView {
            liquid.contentView = wrapper
        } else {
            wrapper.autoresizingMask = [.width, .height]
            self.glassView.addSubview(wrapper)
        }
        self.addSubview(self.glassView)
        self.applySystemAppearance(isDark: isDarkMode)
        self.updateLightRimGeometry()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func applySystemAppearance(isDark: Bool) {
        guard self.adaptsToSystemAppearance else { return }
        let targetAppearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        self.glassView.appearance = targetAppearance
        if let burn = self.burnView {
            if isDark {
                // Dark Mode: calibrated linearBurn 0.67 matches native dark desktop widgets (rgb 0,73,118 vs 2,69,108).
                burn.layer?.backgroundColor = NSColor(srgbRed: 0.67, green: 0.67, blue: 0.67, alpha: 1.0).cgColor
                burn.layer?.compositingFilter = "linearBurnBlendMode"
            } else {
                // Light Mode: calibrated colorBurn 0.68 matches native daytime Liquid Glass widgets (rgb 87,160,211 vs 92,161,209).
                burn.layer?.backgroundColor = NSColor(srgbRed: 0.68, green: 0.68, blue: 0.68, alpha: 1.0).cgColor
                burn.layer?.compositingFilter = "colorBurnBlendMode"
            }
        }
        self.lightRimView?.isHidden = isDark
        self.needsDisplay = true
    }

    func setEmbeddedView(_ view: NSView) {
        self.embeddedView?.removeFromSuperview()
        self.embeddedView = view
        view.frame = self.contentHost.bounds
        view.autoresizingMask = [.width, .height]
        self.contentHost.addSubview(view)
    }

    override func layout() {
        super.layout()
        self.applyLayoutGeometry()
    }

    func applyLayoutGeometry() {
        let cardRect = self.bounds.insetBy(dx: self.inset, dy: self.inset)
        self.glassView.frame = cardRect
        if #available(macOS 26.0, *), let liquid = self.glassView as? NSGlassEffectView {
            liquid.cornerRadius = self.cornerRadius
        } else if let vfx = self.glassView as? NSVisualEffectView {
            vfx.maskImage = Self.makeRoundedMask(size: cardRect.size, cornerRadius: self.cornerRadius)
        }
        let innerBounds = NSRect(origin: .zero, size: cardRect.size)
        self.contentHost.frame = innerBounds
        self.burnView?.frame = innerBounds
        self.lightRimView?.frame = innerBounds
        self.updateLightRimGeometry()
        self.embeddedView?.frame = innerBounds
    }

    private func updateLightRimGeometry() {
        guard let grad = self.lightRimGradient, let mask = self.lightRimMask else { return }
        let bounds = self.contentHost.bounds
        guard bounds.width > 2, bounds.height > 2 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        grad.frame = bounds
        let insetRect = bounds.insetBy(dx: 0.65, dy: 0.65)
        let r = max(0, self.cornerRadius - 0.65)
        mask.path = CGPath(roundedRect: insetRect, cornerWidth: r, cornerHeight: r, transform: nil)
        CATransaction.commit()
    }

    private static func makeGlassView(
        frame: NSRect,
        cornerRadius: CGFloat,
        adaptsToSystemAppearance: Bool,
        isDarkMode: Bool,
        solidTintAlpha: CGFloat) -> NSView
    {
        let appearance = NSAppearance(named: (adaptsToSystemAppearance && !isDarkMode) ? .aqua : .darkAqua)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: frame)
            glass.appearance = appearance
            glass.style = .clear
            glass.cornerRadius = cornerRadius
            if !adaptsToSystemAppearance {
                glass.tintColor = NSColor(white: 0.02, alpha: solidTintAlpha)
            }
            return glass
        }
        let vfx = NSVisualEffectView(frame: frame)
        vfx.appearance = appearance
        vfx.blendingMode = .behindWindow
        vfx.material = adaptsToSystemAppearance ? (isDarkMode ? .fullScreenUI : .hudWindow) : .fullScreenUI
        vfx.state = .active
        vfx.maskImage = Self.makeRoundedMask(size: frame.size, cornerRadius: cornerRadius)
        return vfx
    }

    private static func makeRoundedMask(size: NSSize, cornerRadius: CGFloat) -> NSImage {
        let w = max(1, size.width)
        let h = max(1, size.height)
        let image = NSImage(size: NSSize(width: w, height: h))
        image.lockFocus()
        NSColor.black.setFill()
        let path = NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: w, height: h), xRadius: cornerRadius, yRadius: cornerRadius)
        path.fill()
        image.unlockFocus()
        return image
    }
}

/// Borderless desktop-level widget window behaving identically to native macOS desktop widgets.
@MainActor
private final class DesktopWidgetWindow: NSWindow {
    var onDragStart: (() -> Void)?
    var onDragMove: ((NSPoint) -> Void)?
    var onDragEnd: ((NSPoint) -> Void)?
    var onLeftClick: ((NSPoint) -> Void)?
    var onRightClick: ((NSEvent) -> Void)?

    private var trackingLeft = false
    private var didDrag = false
    private var downScreenPoint = NSPoint.zero
    private var downWindowPoint = NSPoint.zero
    private var downOrigin = NSPoint.zero

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .rightMouseDown:
            self.onRightClick?(event)
            return
        case .leftMouseDown:
            if event.modifierFlags.contains(.control) {
                self.onRightClick?(event)
                return
            }
            self.trackingLeft = true
            self.didDrag = false
            self.downScreenPoint = NSEvent.mouseLocation
            self.downWindowPoint = event.window === self
                ? event.locationInWindow
                : self.convertPoint(fromScreen: event.locationInWindow)
            self.downOrigin = self.frame.origin
            return
        case .leftMouseDragged:
            guard self.trackingLeft else { break }
            let current = NSEvent.mouseLocation
            let dx = current.x - self.downScreenPoint.x
            let dy = current.y - self.downScreenPoint.y
            if !self.didDrag, hypot(dx, dy) > 4 {
                self.didDrag = true
                self.onDragStart?()
            }
            if self.didDrag {
                let targetOrigin = NSPoint(x: self.downOrigin.x + dx, y: self.downOrigin.y + dy)
                self.onDragMove?(targetOrigin)
            }
            return
        case .leftMouseUp:
            guard self.trackingLeft else { break }
            let dragged = self.didDrag
            let clickPoint = self.downWindowPoint
            self.trackingLeft = false
            self.didDrag = false
            if dragged {
                self.onDragEnd?(self.frame.origin)
            } else {
                self.onLeftClick?(clickPoint)
            }
            return
        default:
            break
        }
        super.sendEvent(event)
    }
}

@MainActor
private final class DesktopDetailPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class FourOrbController: NSObject {
    private static let layoutKey = "fourOrbs.desktop.layout"
    private static let iconStyleKey = "fourOrbs.desktop.iconStyle"
    private static let antigravityMetricKey = "fourOrbs.antigravity.displayMetric"

    /// Native macOS desktop widget layer (identical to NotificationCenter desktop widgets).
    private static var desktopWidgetLevel: NSWindow.Level {
        NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 2)
    }

    private let defaults = UserDefaults.standard
    private var widgetWindow: DesktopWidgetWindow?
    private var widgetContainer: NativeGlassCardContainer?
    private var widgetHost: DesktopWidgetHostView?
    private var detailPanel: DesktopDetailPanel?
    private var detailContainer: NativeGlassCardContainer?
    private var detailHost: DesktopDetailHostView?

    private var layout: DesktopWidgetLayout
    private var iconStyle: DesktopWidgetIconStyle
    private var antigravityMetric: AntigravityDisplayMetric
    private var selected: UsageProvider?
    private var hovered: UsageProvider?
    private var readings = OrbExamples.rows(false)
    private var demo = false
    private var globalMouseMonitor: Any?
    private var localKeyMonitor: Any?
    private var detailOpenedAt: Date = .distantPast
    private var wakeRefreshTask: Task<Void, Never>?
    private var chromeRefreshTask: Task<Void, Never>?
    private var lastChromeRefreshTriggerAt: Date = .distantPast
    private var lastFrontmostBundleID: String?
    private var appearanceObservation: NSKeyValueObservation?
    private var lastAppliedDarkMode: Bool?
    private var activityToken: NSObjectProtocol?
    private var timer: Timer?

    #if COCKPIT_REVIEW || COCKPIT_ONCE
    private let links = OrbConnections { _, _ in throw OrbCockpit.Issue.locked }
    #else
    private let links = OrbConnections()
    #endif

    override init() {
        self.layout = UserDefaults.standard.string(forKey: Self.layoutKey)
            .flatMap(DesktopWidgetLayout.init(rawValue:)) ?? .grid2x2
        self.iconStyle = UserDefaults.standard.string(forKey: Self.iconStyleKey)
            .flatMap(DesktopWidgetIconStyle.init(rawValue:)) ?? .statusLogo
        self.antigravityMetric = UserDefaults.standard.string(forKey: Self.antigravityMetricKey)
            .flatMap(AntigravityDisplayMetric.init(rawValue:)) ?? .geminiMin
        super.init()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(self.screenChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(self.systemDidWake),
            name: NSWorkspace.didWakeNotification,
            object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(self.systemDidWake),
            name: NSWorkspace.screensDidWakeNotification,
            object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(self.systemDidWake),
            name: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil)
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(self.systemDidWake),
            name: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil)
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(self.systemThemeChanged),
            name: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(self.otherAppActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(self.appDidLaunch(_:)),
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(self.activeSpaceDidChange),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil)

        // Prevent macOS App Nap from deferring our lightweight background refresh timer while still allowing idle sleep.
        self.activityToken = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep],
            reason: "Keep desktop AI quota widget refreshes timely")

        self.appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.syncSystemAppearance()
            }
        }

        self.links.changed = { [weak self] in self?.update() }
        self.setupDesktopWidget()
        self.update()
        self.startPeriodicTimer()
        // Restore Keychain/CLI connections on the next runloop turn so the desktop widget displays immediately.
        DispatchQueue.main.async { [weak self] in
            self?.links.restoreSavedConnections()
            self?.update()
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
    }

    func reopen() {
        self.widgetWindow?.orderFrontRegardless()
        if self.selected == nil {
            self.selectProvider(.antigravity)
        }
    }

    // MARK: - Persistence Keys

    private func originXKey(for layout: DesktopWidgetLayout) -> String { "fourOrbs.desktop.v2.originX.\(layout.rawValue)" }
    private func originYKey(for layout: DesktopWidgetLayout) -> String { "fourOrbs.desktop.v2.originY.\(layout.rawValue)" }

    // MARK: - Desktop Widget Window Setup

    private func setupDesktopWidget() {
        let winSize = self.layout.windowSize
        let frame = self.initialWidgetFrame(for: self.layout)

        let window = DesktopWidgetWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = Self.desktopWidgetLevel
        window.hidesOnDeactivate = false
        window.canHide = false
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.title = "AI 模型额度"

        let isDark = self.isSystemDarkMode
        let container = NativeGlassCardContainer(
            frame: NSRect(origin: .zero, size: winSize),
            inset: DesktopWidgetLayout.windowInset,
            cornerRadius: DesktopWidgetLayout.cornerRadius,
            adaptsToSystemAppearance: true,
            isDarkMode: isDark)
        self.lastAppliedDarkMode = isDark
        let host = DesktopWidgetHostView(rootView: self.makeWidgetView())
        host.sizingOptions = []
        container.setEmbeddedView(host)
        window.contentView = container

        window.onDragStart = { [weak self] in
            self?.dismissDetail()
        }
        window.onDragMove = { [weak self] origin in
            self?.moveWidget(to: origin)
        }
        window.onDragEnd = { [weak self] origin in
            self?.saveWidgetOrigin(origin)
        }
        window.onLeftClick = { [weak self] point in
            self?.handleTileClick(at: point)
        }
        window.onRightClick = { [weak self] event in
            self?.showContextMenu(event: event)
        }

        self.widgetWindow = window
        self.widgetContainer = container
        self.widgetHost = host
        window.orderFrontRegardless()
    }

    private func makeWidgetView() -> DesktopOrbWidgetView {
        DesktopOrbWidgetView(
            readings: self.readings,
            layout: self.layout,
            iconStyle: self.iconStyle,
            selected: self.selected,
            hovered: self.hovered,
            pending: self.links.pending,
            showingDemo: self.demo,
            onHoverChange: { [weak self] provider in
                guard let self, self.hovered != provider else { return }
                self.hovered = provider
                self.widgetHost?.rootView = self.makeWidgetView()
            })
    }

    private func initialWidgetFrame(for layout: DesktopWidgetLayout) -> NSRect {
        let size = layout.windowSize
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let xKey = self.originXKey(for: layout)
        let yKey = self.originYKey(for: layout)
        if self.defaults.object(forKey: xKey) != nil,
           self.defaults.object(forKey: yKey) != nil
        {
            let saved = NSPoint(x: self.defaults.double(forKey: xKey), y: self.defaults.double(forKey: yKey))
            let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(saved) }) ?? screen
            let clampArea = targetScreen?.visibleFrame ?? visible
            return Self.clamp(NSRect(origin: saved, size: size), to: clampArea)
        }
        // Align pixel-for-pixel with native macOS desktop widgets:
        // 2x2 (180x180) slots right beside Battery (8, 221) and directly under Weather (188, 41).
        // 1x4 (360x112) spans directly below Battery + 2x2 slot (8, 401).
        let screenMinX = screen?.frame.minX ?? 0
        let screenMaxY = screen?.frame.maxY ?? visible.maxY
        let defaultX: CGFloat = layout == .grid2x2 ? screenMinX + 188 : screenMinX + 8
        let defaultTop: CGFloat = layout == .grid2x2 ? 221 : 401
        let defaultY = screenMaxY - defaultTop - size.height
        return Self.clamp(NSRect(x: defaultX, y: defaultY, width: size.width, height: size.height), to: visible)
    }

    private func moveWidget(to origin: NSPoint) {
        guard let window = self.widgetWindow else { return }
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? window.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? window.frame
        let target = Self.clamp(NSRect(origin: origin, size: window.frame.size), to: visible)
        window.setFrameOrigin(target.origin)
    }

    private func saveWidgetOrigin(_ origin: NSPoint) {
        self.defaults.set(origin.x, forKey: self.originXKey(for: self.layout))
        self.defaults.set(origin.y, forKey: self.originYKey(for: self.layout))
    }

    private func applyLayout(_ newLayout: DesktopWidgetLayout) {
        guard self.layout != newLayout else { return }
        self.dismissDetail()
        self.layout = newLayout
        self.defaults.set(newLayout.rawValue, forKey: Self.layoutKey)
        guard let window = self.widgetWindow else { return }
        let target = self.initialWidgetFrame(for: newLayout)
        window.setFrame(target, display: true)
        self.widgetContainer?.frame = NSRect(origin: .zero, size: target.size)
        self.widgetContainer?.needsLayout = true
        self.widgetHost?.rootView = self.makeWidgetView()
    }

    private func applyIconStyle(_ newStyle: DesktopWidgetIconStyle) {
        guard self.iconStyle != newStyle else { return }
        self.iconStyle = newStyle
        self.defaults.set(newStyle.rawValue, forKey: Self.iconStyleKey)
        self.widgetHost?.rootView = self.makeWidgetView()
    }

    @objc private func resetPosition() {
        self.defaults.removeObject(forKey: self.originXKey(for: self.layout))
        self.defaults.removeObject(forKey: self.originYKey(for: self.layout))
        guard let window = self.widgetWindow else { return }
        let frame = self.initialWidgetFrame(for: self.layout)
        window.setFrame(frame, display: true, animate: true)
        if self.detailPanel?.isVisible == true {
            self.renderDetailPanel()
        }
    }

    // MARK: - Tile Click & Detail Popover

    private func handleTileClick(at windowPoint: NSPoint) {
        let inset = DesktopWidgetLayout.windowInset
        let cardSize = self.layout.cardSize
        let cardRect = NSRect(x: inset, y: inset, width: cardSize.width, height: cardSize.height)
        guard cardRect.contains(windowPoint) else { return }

        let localX = windowPoint.x - cardRect.minX
        let localY = windowPoint.y - cardRect.minY
        let index: Int
        switch self.layout {
        case .grid2x2:
            let isTopRow = localY >= cardSize.height / 2
            let isLeftCol = localX < cardSize.width / 2
            switch (isTopRow, isLeftCol) {
            case (true, true): index = 0
            case (true, false): index = 1
            case (false, true): index = 2
            case (false, false): index = 3
            }
        case .row1x4:
            index = min(3, max(0, Int((localX / cardSize.width) * 4)))
        }
        guard index < UsageOrbReading.order.count else { return }
        self.selectProvider(UsageOrbReading.order[index])
    }

    private func selectProvider(_ provider: UsageProvider) {
        if self.selected == provider, self.detailPanel?.isVisible == true {
            self.dismissDetail()
            return
        }
        self.selected = provider
        if !self.demo, self.links.enabled.contains(provider) {
            self.links.refreshIfOlderThan(12, provider: provider)
        }
        self.widgetHost?.rootView = self.makeWidgetView()
        self.renderDetailPanel()
    }

    private func renderDetailPanel() {
        guard let provider = self.selected,
              let widgetWindow = self.widgetWindow,
              let reading = self.readings.first(where: { $0.provider == provider })
        else {
            self.dismissDetail()
            return
        }

        let inset: CGFloat = 8
        let detailView = DesktopOrbDetailView(
            reading: reading,
            isConnected: self.links.enabled.contains(provider),
            isPending: self.links.pending.contains(provider),
            showingDemo: self.demo,
            refreshIntervalLabel: DesktopRefreshInterval.closest(to: self.links.refreshInterval).footerLabel,
            onRefresh: { [weak self] in
                self?.links.refresh(provider)
            },
            onConnect: { [weak self] in
                guard let self else { return }
                self.links.confirm(provider)
                self.update()
            },
            onReconfigure: (provider == .gemini || provider == .deepseek) ? { [weak self] in
                guard let self else { return }
                self.links.reconfigure(provider)
                self.update()
            } : nil,
            onOpenWebViewLogin: self.links.needsWebViewLogin(provider) ? { [weak self] in
                self?.dismissDetail()
                self?.links.startGeminiWebViewLogin()
            } : nil,
            onOpenDiskAccess: self.links.needsFullDiskAccess(provider) ? {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                    NSWorkspace.shared.open(url)
                }
            } : nil,
            onOpenGeminiInChrome: self.links.needsChromeGeminiPage(provider) ? { [weak self] in
                self?.openGeminiUsageInChrome()
            } : nil,
            onDisconnect: { [weak self] in
                guard let self else { return }
                self.links.disconnect(provider)
                self.update()
            },
            onClose: { [weak self] in
                self?.dismissDetail()
            })

        if self.detailPanel == nil {
            let panel = DesktopDetailPanel(
                contentRect: .zero,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.isReleasedWhenClosed = false

            let initial = NSSize(width: DesktopOrbDetailView.width + inset * 2, height: 320)
            let container = NativeGlassCardContainer(
                frame: NSRect(origin: .zero, size: initial),
                inset: inset,
                cornerRadius: DesktopOrbDetailView.cornerRadius,
                adaptsToSystemAppearance: false,
                isDarkMode: true,
                solidTintAlpha: 0.78)
            let host = DesktopDetailHostView(rootView: detailView)
            host.sizingOptions = [.intrinsicContentSize]
            container.setEmbeddedView(host)
            panel.contentView = container

            self.detailPanel = panel
            self.detailContainer = container
            self.detailHost = host
        } else {
            self.detailHost?.rootView = detailView
        }

        guard let panel = self.detailPanel, let host = self.detailHost, let container = self.detailContainer else { return }
        host.setFrameSize(NSSize(width: DesktopOrbDetailView.width, height: 1000))
        host.invalidateIntrinsicContentSize()
        host.layoutSubtreeIfNeeded()
        let intrinsic = host.intrinsicContentSize.height
        let fitting = host.fittingSize.height
        let measured = max(intrinsic > 0 ? intrinsic : 0, fitting > 0 ? fitting : 0)
        let cardHeight = max(180, min(560, ceil(measured > 20 ? measured : 280)))
        let panelSize = NSSize(width: DesktopOrbDetailView.width + inset * 2, height: cardHeight + inset * 2)

        let screen = widgetWindow.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = (screen?.visibleFrame ?? widgetWindow.frame).insetBy(dx: 4, dy: 4)
        let wf = widgetWindow.frame
        let gap: CGFloat = 4

        let origin: NSPoint
        switch self.layout {
        case .grid2x2:
            let rightX = wf.maxX + gap - inset
            let leftX = wf.minX - gap - panelSize.width + inset
            let x = (rightX + panelSize.width <= visible.maxX) ? rightX : (leftX >= visible.minX ? leftX : visible.maxX - panelSize.width)
            let y = wf.maxY - panelSize.height
            origin = NSPoint(x: x, y: y)
        case .row1x4:
            let colIndex = CGFloat(UsageOrbReading.order.firstIndex(of: provider) ?? 0)
            let colCenterX = wf.minX + DesktopWidgetLayout.windowInset + (colIndex + 0.5) * (self.layout.cardSize.width / 4)
            let x = colCenterX - panelSize.width / 2
            let belowY = wf.minY - gap - panelSize.height + inset
            let aboveY = wf.maxY + gap - inset
            let y = belowY >= visible.minY ? belowY : aboveY
            origin = NSPoint(x: x, y: y)
        }
        let target = Self.clamp(NSRect(origin: origin, size: panelSize), to: visible)

        self.detailOpenedAt = Date()
        self.installDismissMonitors()

        panel.setFrame(target, display: true)
        container.frame = NSRect(origin: .zero, size: target.size)
        container.applyLayoutGeometry()
        host.frame = NSRect(origin: .zero, size: NSSize(width: DesktopOrbDetailView.width, height: cardHeight))
        host.needsLayout = true
        container.needsLayout = true
        container.layoutSubtreeIfNeeded()
        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }

    private func dismissDetail() {
        self.removeDismissMonitors()
        self.detailPanel?.orderOut(nil)
        if self.selected != nil {
            self.selected = nil
            self.widgetHost?.rootView = self.makeWidgetView()
        }
    }

    private func installDismissMonitors() {
        if self.globalMouseMonitor == nil {
            self.globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown])
            { [weak self] _ in
                Task { @MainActor in
                    guard let self,
                          self.detailPanel?.isVisible == true,
                          Date().timeIntervalSince(self.detailOpenedAt) > 0.15
                    else { return }
                    let point = NSEvent.mouseLocation
                    let insideWidget = self.widgetWindow?.frame.contains(point) ?? false
                    let insideDetail = self.detailPanel?.frame.contains(point) ?? false
                    if !insideWidget && !insideDetail {
                        self.dismissDetail()
                    }
                }
            }
        }
        if self.localKeyMonitor == nil {
            self.localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.keyCode == 53 {
                    self?.dismissDetail()
                    return nil
                }
                return event
            }
        }
    }

    private func removeDismissMonitors() {
        if let monitor = self.globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            self.globalMouseMonitor = nil
        }
        if let monitor = self.localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            self.localKeyMonitor = nil
        }
    }

    // MARK: - Right-Click Context Menu

    private func showContextMenu(event: NSEvent) {
        guard let contentView = self.widgetWindow?.contentView else { return }
        let menu = NSMenu()

        // Layout switcher (2x2 & 1x4)
        let layoutItem = NSMenuItem(title: "布局组合", action: nil, keyEquivalent: "")
        let layoutMenu = NSMenu()
        for option in DesktopWidgetLayout.allCases {
            let item = NSMenuItem(title: option.title, action: #selector(self.selectLayoutAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option.rawValue
            item.state = self.layout == option ? .on : .off
            layoutMenu.addItem(item)
        }
        layoutItem.submenu = layoutMenu
        menu.addItem(layoutItem)

        // Icon style switcher (original notification bar icon vs original four-orbs sphere)
        let styleItem = NSMenuItem(title: "图标样式", action: nil, keyEquivalent: "")
        let styleMenu = NSMenu()
        for option in DesktopWidgetIconStyle.allCases {
            let item = NSMenuItem(title: option.title, action: #selector(self.selectIconStyleAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option.rawValue
            item.state = self.iconStyle == option ? .on : .off
            styleMenu.addItem(item)
        }
        styleItem.submenu = styleMenu
        menu.addItem(styleItem)

        menu.addItem(.separator())

        let refreshItem = NSMenuItem(title: "全部刷新", action: #selector(self.refreshAllAction), keyEquivalent: "")
        refreshItem.target = self
        refreshItem.isEnabled = !self.demo && !self.links.enabled.isEmpty
        menu.addItem(refreshItem)

        let freqItem = NSMenuItem(title: "自动刷新频率", action: nil, keyEquivalent: "")
        let freqMenu = NSMenu()
        let currentFreq = DesktopRefreshInterval.closest(to: self.links.refreshInterval)
        for option in DesktopRefreshInterval.allCases {
            let item = NSMenuItem(title: option.menuTitle, action: #selector(self.selectRefreshIntervalAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option.rawValue
            item.state = currentFreq == option ? .on : .off
            freqMenu.addItem(item)
        }
        freqItem.submenu = freqMenu
        menu.addItem(freqItem)

        let agMetricItem = NSMenuItem(title: "反重力主显指标", action: nil, keyEquivalent: "")
        let agMetricMenu = NSMenu()
        for option in AntigravityDisplayMetric.allCases {
            let item = NSMenuItem(title: option.menuTitle, action: #selector(self.selectAntigravityMetricAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option.rawValue
            item.state = self.antigravityMetric == option ? .on : .off
            agMetricMenu.addItem(item)
        }
        agMetricItem.submenu = agMetricMenu
        menu.addItem(agMetricItem)

        let connMenuItem = NSMenuItem(title: "连接管理", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for provider in UsageOrbReading.order {
            let connected = self.links.enabled.contains(provider)
            let name = self.readings.first(where: { $0.provider == provider })?.displayTitle ?? provider.rawValue
            let item = NSMenuItem(
                title: connected ? "\(name)（已连接 · 点击断开）" : "连接 \(name)…",
                action: #selector(self.toggleProviderConnection(_:)),
                keyEquivalent: "")
            item.target = self
            item.representedObject = provider.rawValue
            item.state = connected ? .on : .off
            submenu.addItem(item)
        }
        connMenuItem.submenu = submenu
        menu.addItem(connMenuItem)

        menu.addItem(.separator())

        let demoItem = NSMenuItem(
            title: self.demo ? "退出样式演示（显示真实额度）" : "样式演示数据",
            action: #selector(self.toggleDemoAction),
            keyEquivalent: "")
        demoItem.target = self
        menu.addItem(demoItem)

        let resetItem = NSMenuItem(title: "重置桌面位置", action: #selector(self.resetPosition), keyEquivalent: "")
        resetItem.target = self
        menu.addItem(resetItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 AI 额度桌面组件", action: #selector(self.quitAction), keyEquivalent: "")
        quitItem.target = self
        menu.addItem(quitItem)

        NSMenu.popUpContextMenu(menu, with: event, for: contentView)
    }

    @objc private func selectLayoutAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let chosen = DesktopWidgetLayout(rawValue: raw) else { return }
        self.applyLayout(chosen)
    }

    @objc private func selectIconStyleAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let chosen = DesktopWidgetIconStyle(rawValue: raw) else { return }
        self.applyIconStyle(chosen)
    }

    @objc private func refreshAllAction() {
        self.links.refreshAll()
    }

    @objc private func selectRefreshIntervalAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? Int,
              let chosen = DesktopRefreshInterval(rawValue: raw) else { return }
        self.links.setRefreshInterval(chosen.seconds)
    }

    @objc private func selectAntigravityMetricAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let chosen = AntigravityDisplayMetric(rawValue: raw) else { return }
        self.antigravityMetric = chosen
        self.defaults.set(chosen.rawValue, forKey: Self.antigravityMetricKey)
        self.update()
    }

    @objc private func toggleProviderConnection(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let provider = UsageOrbReading.order.first(where: { $0.rawValue == raw }) else { return }
        if self.demo { self.demo = false }
        if self.links.enabled.contains(provider) {
            self.links.disconnect(provider)
        } else {
            self.links.confirm(provider)
        }
        self.update()
    }

    @objc private func toggleDemoAction() {
        self.demo.toggle()
        self.update()
    }

    @objc private func quitAction() {
        self.dismissDetail()
        self.timer?.invalidate()
        self.timer = nil
        if let token = self.activityToken {
            ProcessInfo.processInfo.endActivity(token)
            self.activityToken = nil
        }
        NSApp.terminate(nil)
    }

    // MARK: - Refresh & Lifecycle

    private func currentReadings() -> [UsageOrbReading] {
        let base = self.demo ? OrbExamples.rows(true) : self.links.rows()
        let metric = self.antigravityMetric
        return base.map { $0.applyingAntigravityMetric(metric) }
    }

    private func update() {
        self.readings = self.currentReadings()
        self.widgetHost?.rootView = self.makeWidgetView()
        if self.detailPanel?.isVisible == true {
            self.renderDetailPanel()
        }
    }

    private func startPeriodicTimer() {
        self.timer?.invalidate()
        let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.syncSystemAppearance()
                self.links.tick()
                if !self.demo {
                    let next = self.currentReadings()
                    if next != self.readings || self.detailPanel?.isVisible == true {
                        self.readings = next
                        self.widgetHost?.rootView = self.makeWidgetView()
                        if self.detailPanel?.isVisible == true {
                            self.renderDetailPanel()
                        }
                    }
                }
            }
        }
        t.tolerance = 1.0
        RunLoop.main.add(t, forMode: .common)
        self.timer = t
    }

    @objc private func screenChanged() {
        guard let window = self.widgetWindow else { return }
        let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? window.frame
        let clamped = Self.clamp(window.frame, to: visible)
        window.setFrame(clamped, display: true)
        if self.detailPanel?.isVisible == true {
            self.renderDetailPanel()
        }
    }

    private var isSystemDarkMode: Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private func syncSystemAppearance(force: Bool = false) {
        let isDark = self.isSystemDarkMode
        guard force || self.lastAppliedDarkMode != isDark else { return }
        self.lastAppliedDarkMode = isDark
        self.widgetContainer?.applySystemAppearance(isDark: isDark)
    }

    @objc private func systemThemeChanged() {
        self.syncSystemAppearance()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            self?.syncSystemAppearance()
        }
    }

    @objc private func systemDidWake() {
        self.syncSystemAppearance()
        self.wakeRefreshTask?.cancel()
        self.wakeRefreshTask = Task { @MainActor [weak self] in
            // Coalesce didWake + screensDidWake + screenIsUnlocked, cancel any pre-sleep hung CLI job, then refresh and retry.
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled, let self else { return }
            self.syncSystemAppearance()
            self.links.refreshOnWake()
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            self.syncSystemAppearance()
            self.links.retryTransientFailures()
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard !Task.isCancelled else { return }
            self.links.retryTransientFailures()
        }
    }

    private func openGeminiUsageInChrome() {
        guard let url = URL(string: "https://gemini.google.com/usage") else { return }
        self.dismissDetail()
        if let chromeURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.open([url], withApplicationAt: chromeURL, configuration: config)
        } else {
            NSWorkspace.shared.open(url)
        }
        self.scheduleChromeGeminiRefresh(delays: [5, 12, 25], force: true)
    }

    private func scheduleChromeGeminiRefresh(delays: [Int], force: Bool = false) {
        guard self.links.isGeminiChromeSync else { return }
        if !force, Date().timeIntervalSince(self.lastChromeRefreshTriggerAt) < 20 { return }
        self.lastChromeRefreshTriggerAt = Date()
        self.chromeRefreshTask?.cancel()
        self.chromeRefreshTask = Task { @MainActor [weak self] in
            var previous = 0
            for delay in delays {
                let delta = max(1, delay - previous)
                previous = delay
                try? await Task.sleep(nanoseconds: UInt64(delta) * 1_000_000_000)
                guard !Task.isCancelled, let self, self.links.isGeminiChromeSync else { return }
                if !force && !self.links.shouldAutoRefreshGeminiOnChromeActivity { return }
                self.links.refresh(.gemini)
            }
        }
    }

    @objc private func appDidLaunch(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == "com.google.Chrome"
        else { return }
        self.scheduleChromeGeminiRefresh(delays: [3, 10, 25], force: true)
    }

    @objc private func activeSpaceDidChange() {
        guard !self.demo else { return }
        self.syncSystemAppearance()
        self.links.refreshIfOlderThan(20)
    }

    @objc private func otherAppActivated(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        let newBundleID = app?.bundleIdentifier
        let previousBundleID = self.lastFrontmostBundleID
        self.lastFrontmostBundleID = newBundleID

        if newBundleID == "com.apple.finder", !self.demo {
            // Returning to Desktop: refresh any reading older than 20s so desktop numbers are up to date.
            self.links.refreshIfOlderThan(20)
        }

        if newBundleID == "com.google.Chrome", self.links.shouldAutoRefreshGeminiOnChromeActivity {
            self.scheduleChromeGeminiRefresh(delays: [4, 14])
        } else if previousBundleID == "com.google.Chrome",
                  newBundleID != "com.google.Chrome",
                  self.links.shouldAutoRefreshGeminiOnChromeActivity
        {
            // User just left Chrome after refreshing gemini.google.com/usage; pick up newly flushed cookies immediately.
            self.scheduleChromeGeminiRefresh(delays: [2, 8], force: true)
        }

        guard self.detailPanel?.isVisible == true,
              Date().timeIntervalSince(self.detailOpenedAt) > 0.25
        else { return }
        if app?.processIdentifier == getpid() {
            return
        }
        self.dismissDetail()
    }

    nonisolated static func clamp(_ frame: NSRect, to visible: NSRect) -> NSRect {
        let width = min(frame.width, visible.width)
        let height = min(frame.height, visible.height)
        return NSRect(
            x: min(max(frame.minX, visible.minX), visible.maxX - width),
            y: min(max(frame.minY, visible.minY), visible.maxY - height),
            width: width,
            height: height)
    }
}
