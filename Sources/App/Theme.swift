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
    static var primary: Color { Accent.current.map { pair(Accent.light($0), Accent.dark($0)) } ?? pair(0x796295, 0xc9abe6) }
    static var onPrimary: Color { Accent.current.map { pair(0xffffff, Accent.mix($0, 0x000000, 0.75)) } ?? pair(0xffffff, 0x21182b) }
    static var selected: Color { Accent.current.map { pair(Accent.mix($0, 0xfdfeff, 0.92), Accent.mix($0, 0x11131a, 0.78)) } ?? pair(0xf4f0f8, 0x292336) }
    static var selectedBorder: Color { Accent.current.map { pair(Accent.mix($0, 0xfdfeff, 0.6), Accent.mix(Accent.dark($0), 0x11131a, 0.4)) } ?? pair(0xc5b6d5, 0x856d9f) }
    static let success = pair(0x0f6e3c, 0x4ade80)
    static let warning = pair(0x854d0e, 0xfbbf24)
    static let high = pair(0xa4370d, 0xff9966)
    static let danger = pair(0xbe123c, 0xfd7c90)
    static var download: Color { primary }
    static let upload = pair(0x0369a1, 0x60a5fa)

    fileprivate static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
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

/// The user's own accent colour. Lightness is adjusted until text in it can be read on the page.
enum Accent {
    /// Six hex digits; empty is Verge's purple.
    static var current: UInt32? { UserDefaults.standard.string(forKey: "accent").flatMap { UInt32($0, radix: 16) } }

    struct Preset { var name: String; var value: String; var color: Color }
    static var presets: [Preset] {
        [Preset(name: L("紫色"), value: "", color: Theme.pair(0x796295, 0xc9abe6))]
            + [(L("藍色"), 0x3b6cb7), (L("青色"), 0x2b7a78), (L("綠色"), 0x3d7a5a), (L("琥珀色"), 0xa66321), (L("玫瑰色"), 0xb04868)]
            .map { (name: String, hex: UInt32) in Preset(name: name, value: String(hex, radix: 16), color: Theme.pair(light(hex), dark(hex))) }
    }

    static func text(_ color: Color) -> String {
        var (r, g, b): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: nil)
        let parts = [r, g, b].map { UInt32((min(max($0, 0), 1) * 255).rounded()) }
        return String(format: "%06x", parts[0] << 16 | parts[1] << 8 | parts[2])
    }

    static func mix(_ a: UInt32, _ b: UInt32, _ share: Double) -> UInt32 {
        [16, 8, 0].reduce(0) { $0 | UInt32((Double(a >> $1 & 255) * (1 - share) + Double(b >> $1 & 255) * share).rounded()) << $1 }
    }
    private static func luminance(_ hex: UInt32) -> Double {
        let parts = [16, 8, 0].map { shift -> Double in
            let value = Double(hex >> UInt32(shift) & 255) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]
    }
    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let pair = [luminance(a), luminance(b)].sorted()
        return (pair[1] + 0.05) / (pair[0] + 0.05)
    }
    private static func adjust(_ hex: UInt32, toward: UInt32, on page: UInt32, _ enough: Double) -> UInt32 {
        for step in 0..<20 { let color = mix(hex, toward, Double(step) * 0.05); if contrast(color, page) >= enough { return color } }
        return toward
    }
    static func light(_ hex: UInt32) -> UInt32 { adjust(hex, toward: 0x000000, on: 0xf3f5fb, 4.6) }
    static func dark(_ hex: UInt32) -> UInt32 { adjust(hex, toward: 0xffffff, on: 0x202433, 7) }
}
