import SwiftUI

extension EnvironmentValues {
    private struct CLTKey_menuItemHighlighted: EnvironmentKey {
        static var defaultValue: Bool { false }
    }
    var menuItemHighlighted: Bool {
        get { self[CLTKey_menuItemHighlighted.self] }
        set { self[CLTKey_menuItemHighlighted.self] = newValue }
    }
    /// Optional live-refresh monitor injected into menu card views so the provider card
    /// subtitle can reflect the in-flight "Refreshing…" state in place while the NSMenu
    /// stays open, without rebuilding the menu during AppKit tracking.
    private struct CLTKey_menuCardRefreshMonitor: EnvironmentKey {
        static var defaultValue: MenuCardRefreshMonitor? { nil }
    }
    var menuCardRefreshMonitor: MenuCardRefreshMonitor? {
        get { self[CLTKey_menuCardRefreshMonitor.self] }
        set { self[CLTKey_menuCardRefreshMonitor.self] = newValue }
    }
}

enum MenuHighlightStyle {
    static let selectionText = Color(nsColor: .selectedMenuItemTextColor)
    static let normalPrimaryText = Color(nsColor: .controlTextColor)
    static let normalSecondaryText = Color(nsColor: .secondaryLabelColor)

    static func primary(_ highlighted: Bool) -> Color {
        highlighted ? self.selectionText : self.normalPrimaryText
    }

    static func secondary(_ highlighted: Bool) -> Color {
        highlighted ? self.selectionText : self.normalSecondaryText
    }

    static func error(_ highlighted: Bool) -> Color {
        highlighted ? self.selectionText : Color(nsColor: .systemRed)
    }

    /// Emphasis for a card's status label (for example the active account).
    /// A highlighted row still uses the selection color so contrast is kept.
    static func accent(_ highlighted: Bool) -> Color {
        highlighted ? self.selectionText : Color(nsColor: .controlAccentColor)
    }

    static func progressTrack(_ highlighted: Bool) -> Color {
        highlighted ? self.selectionText.opacity(0.22) : Color(nsColor: .tertiaryLabelColor).opacity(0.22)
    }

    static func progressTint(_ highlighted: Bool, fallback: Color) -> Color {
        highlighted ? self.selectionText : fallback
    }

    static func selectionBackground(_ highlighted: Bool) -> Color {
        highlighted ? Color(nsColor: .selectedContentBackgroundColor) : .clear
    }
}
