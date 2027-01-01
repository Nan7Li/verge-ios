import SwiftUI

/// Verge's palette, from apps/verge/src/appearance.rs (GPL-3.0-or-later).
enum Theme {
    static let background = pair(0xfdfeff, 0x11131a)
    static let frame = pair(0xf3f5fb, 0x0b0d13)
    static let foreground = pair(0x131622, 0xf3f5fa)
    static let secondary = pair(0x555b70, 0x9ea3ba)
    static let border = pair(0xe1e5f0, 0x262b3b)
    static let muted = pair(0xeef0f7, 0x181b26)
    static let card = pair(0xffffff, 0x202433)
    static let primary = pair(0x796295, 0xc9abe6)
    static let onPrimary = pair(0xffffff, 0x21182b)
    static let selected = pair(0xf4f0f8, 0x292336)
    static let selectedBorder = pair(0xc5b6d5, 0x856d9f)
    static let success = pair(0x0f6e3c, 0x4ade80)
    static let warning = pair(0x854d0e, 0xfbbf24)
    static let high = pair(0xa4370d, 0xff9966)
    static let danger = pair(0xbe123c, 0xfd7c90)
    static let download = primary
    static let upload = pair(0x0369a1, 0x60a5fa)

    private static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { UIColor(hex: $0.userInterfaceStyle == .dark ? dark : light) })
    }

    static func text(_ tier: Delay.Tier) -> Color {
        switch tier {
        case .low: success
        case .slow: warning
        case .high: high
        case .failed: danger
        case .untested: secondary
        }
    }
    /// Softer fills for bars; the text colours above are made for reading.
    static func bar(_ tier: Delay.Tier) -> Color {
        switch tier {
        case .low: pair(0x4b997a, 0x62b488)
        case .slow: pair(0xc39452, 0xcfa768)
        case .high: pair(0xc47049, 0xd68965)
        case .failed: pair(0xc46b7b, 0xcf7e8c)
        case .untested: pair(0x999fad, 0x6c7282)
        }
    }
    static func color(_ outbound: Outbound) -> Color {
        switch outbound {
        case .proxy: primary
        case .direct: success
        case .reject: danger
        }
    }
}

private extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
}

enum Look: String, CaseIterable {
    case system, light, dark
    var scheme: ColorScheme? { self == .system ? nil : self == .light ? .light : .dark }
    var title: String { switch self { case .system: L("跟隨系統"); case .light: L("淺色"); case .dark: L("深色") } }
}
