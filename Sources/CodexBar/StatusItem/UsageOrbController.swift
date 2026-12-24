import AppKit
import CodexBarCore
import SwiftUI

@MainActor
private final class OrbStatusHost: NSHostingView<OrbStatusStrip> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class OrbPanelHost: NSHostingView<UsageOrbPanelView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class UsageOrbController: NSObject {
    static let enabledKey = "usageOrbs.enabled"
    static let compactKey = "usageOrbs.compact"
    static let settingsChanged = Notification.Name("CodexBar.UsageOrbs.Settings")
    static let toggleWindow = Notification.Name("CodexBar.UsageOrbs.Toggle")

    private let store: UsageStore
    private let bar: NSStatusBar
    private let defaults: UserDefaults
    private var item: NSStatusItem?
    private var host: OrbStatusHost?
    private var panel: NSPanel?
    private var content: NSHostingView<UsageOrbPanelView>?
    private var selected: UsageProvider?
    private var readings: [UsageOrbReading] = []
    private var timer: Timer?
    private var compact = false
    private var dragged = false
    private var spaceCheck: Task<Void, Never>?

    init(store: UsageStore, bar: NSStatusBar, defaults: UserDefaults) {
        self.store = store
        self.bar = bar
        self.defaults = defaults
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(self.configure), name: Self.settingsChanged, object: nil)
        center.addObserver(self, selector: #selector(self.toggle), name: Self.toggleWindow, object: nil)
        center.addObserver(self, selector: #selector(self.refresh), name: .codexbarUsageSnapshotsDidChange, object: nil)
        center.addObserver(self, selector: #selector(self.screenChanged),
                           name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(self.refresh), name: NSWorkspace.didWakeNotification, object: nil)
        self.configure()
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        self.removeItem()
    }

    private func removeItem() {
        self.spaceCheck?.cancel()
        self.timer?.invalidate()
        self.timer = nil
        self.panel?.orderOut(nil)
        self.host?.removeFromSuperview()
        self.host = nil
        if let item { self.bar.removeStatusItem(item) }
        self.item = nil
    }

    @objc private func configure() {
        guard self.defaults.object(forKey: Self.enabledKey) as? Bool ?? true else {
            self.removeItem()
            return
        }
        if self.item == nil {
            let item = self.bar.statusItem(withLength: OrbStatusStrip.width)
            self.item = item
            if let button = item.button {
                button.target = self
                button.action = #selector(self.toggle)
                let host = OrbStatusHost(rootView: OrbStatusStrip(readings: [], collapsed: false))
                host.sizingOptions = []
                host.translatesAutoresizingMaskIntoConstraints = false
                button.addSubview(host)
                NSLayoutConstraint.activate([
                    host.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                    host.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                    host.widthAnchor.constraint(equalTo: button.widthAnchor),
                    host.heightAnchor.constraint(equalToConstant: 20),
                ])
                self.host = host
            }
            // Only re-evaluate freshness and placement. The existing app owns all provider I/O.
            let timer = Timer(timeInterval: 20, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.refresh()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        self.compact = self.defaults.bool(forKey: Self.compactKey)
        self.renderStrip()
        self.refresh()
    }

    @objc private func refresh() {
        guard self.item != nil else { return }
        let next = self.store.orbitReadings(at: Date())
        guard self.readings != next else { return }
        self.readings = next
        self.renderStrip()
        if self.panel?.isVisible == true { self.renderPanel() }
    }

    private func renderStrip() {
        self.item?.length = self.compact ? NSStatusItem.squareLength : OrbStatusStrip.width
        self.host?.rootView = OrbStatusStrip(readings: self.readings, collapsed: self.compact)
        let help = self.readings.map(\.summary).joined(separator: "\n") + "\n球心为剩余百分比 · 点击展开"
        self.item?.button?.toolTip = help
        self.item?.button?.setAccessibilityLabel(help)
    }

    @objc private func screenChanged() {
        if self.item != nil { self.configure() }
        if self.panel?.isVisible == true { self.renderPanel() }
    }

    @objc private func toggle() {
        guard self.item != nil else { return }
        if self.panel?.isVisible == true {
            self.hide()
            return
        }
        self.refresh()
        self.selected = nil
        if self.panel == nil {
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.level = .floating
            panel.hasShadow = true
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.isReleasedWhenClosed = false
            self.panel = panel
        }
        self.renderPanel(opening: true)
    }

    private func hide() {
        self.panel?.orderOut(nil)
        self.selected = nil
    }

    private func renderPanel(opening: Bool = false) {
        guard let panel, let screen = (self.dragged ? panel.screen : self.item?.button?.window?.screen)
            ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let view = UsageOrbPanelView(
            readings: self.readings, selected: self.selected,
            select: { [weak self] provider in
                guard let self else { return }
                self.selected = self.selected == provider ? nil : provider
                self.renderPanel()
            },
            close: { [weak self] in self?.hide() },
            move: { [weak self] origin in self?.move(to: origin) })
        if let content { content.rootView = view }
        else {
            let content = OrbPanelHost(rootView: view)
            content.sizingOptions = []
            let glass = NSVisualEffectView()
            glass.blendingMode = .behindWindow
            glass.material = .popover
            glass.state = .active
            glass.wantsLayer = true
            glass.layer?.cornerRadius = 26
            glass.layer?.cornerCurve = .continuous
            glass.layer?.masksToBounds = true
            panel.contentView = glass
            content.frame = glass.bounds
            content.autoresizingMask = [.width, .height]
            glass.addSubview(content)
            OrbDragHandle.install(on:glass,move:view.move)
            self.content = content
        }
        let visible = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let walletHeight: CGFloat = 42
        let size = NSSize(width: 352, height: (self.selected == nil ? 212 : 346) + walletHeight)
        // Leave the upper-left widgets and the rightmost desktop icon column clear by default.
        let anchor = self.item?.button?.window?.frame.midX ?? visible.midX
        let x = min(max(visible.midX - size.width / 2, anchor - size.width / 2), visible.maxX - 110 - size.width)
        let top = self.dragged ? panel.frame.maxY : visible.maxY - 84
        let origin = NSPoint(x: self.dragged ? panel.frame.minX : x, y: top - size.height)
        let target = Self.clamp(NSRect(origin: origin, size: size), to: visible)
        guard opening, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            panel.setFrame(target, display: true)
            if opening {
                panel.alphaValue = 1
                panel.orderFrontRegardless()
            }
            return
        }
        panel.alphaValue = 0
        panel.setFrame(Self.clamp(target.offsetBy(dx: 0, dy: 12), to: visible), display: true)
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            panel.animator().setFrame(target, display: true)
            panel.animator().alphaValue = 1
        }
    }

    private func move(to origin: NSPoint) {
        guard let panel, let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? panel.screen ?? NSScreen.main else { return }
        self.dragged = true
        let rect = NSRect(origin: origin, size: panel.frame.size)
        panel.setFrame(Self.clamp(rect, to: screen.visibleFrame.insetBy(dx: 8, dy: 8)), display: true)
    }

    nonisolated static func clamp(_ frame: NSRect, to visible: NSRect) -> NSRect {
        let width = min(frame.width, visible.width)
        let height = min(frame.height, visible.height)
        return NSRect(
            x: min(max(frame.minX, visible.minX), visible.maxX - width),
            y: min(max(frame.minY, visible.minY), visible.maxY - height),
            width: width, height: height)
    }
}
