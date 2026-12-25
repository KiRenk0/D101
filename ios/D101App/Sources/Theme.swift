import SwiftUI
import D101Core

/// 界面配色方案（对齐 Windows/Android 三套主题）。
struct D101Theme {
    let accent: Color
    let paperBg: Color
    let cardBg: Color
    let subtleText: Color
    let border: Color

    static func palette(for name: ThemeName, scheme: ColorScheme) -> D101Theme {
        let dark = scheme == .dark
        switch name {
        case .archive:
            return D101Theme(
                accent: Color(red: 0.72, green: 0.52, blue: 0.22),
                paperBg: dark ? Color(red: 0.11, green: 0.10, blue: 0.08) : Color(red: 0.96, green: 0.94, blue: 0.89),
                cardBg: dark ? Color(red: 0.16, green: 0.14, blue: 0.11) : Color(red: 0.99, green: 0.98, blue: 0.95),
                subtleText: dark ? Color(red: 0.72, green: 0.67, blue: 0.58) : Color(red: 0.45, green: 0.39, blue: 0.31),
                border: dark ? Color.white.opacity(0.12) : Color(red: 0.82, green: 0.76, blue: 0.66)
            )
        case .mythos:
            return D101Theme(
                accent: Color(red: 0.24, green: 0.55, blue: 0.42),
                paperBg: dark ? Color(red: 0.07, green: 0.10, blue: 0.09) : Color(red: 0.93, green: 0.95, blue: 0.94),
                cardBg: dark ? Color(red: 0.11, green: 0.15, blue: 0.13) : Color.white,
                subtleText: dark ? Color(red: 0.62, green: 0.72, blue: 0.67) : Color(red: 0.33, green: 0.42, blue: 0.38),
                border: dark ? Color.white.opacity(0.12) : Color(red: 0.76, green: 0.82, blue: 0.79)
            )
        case .plain:
            return D101Theme(
                accent: Color.accentColor,
                paperBg: dark ? Color(UIColor.systemGroupedBackground) : Color(UIColor.systemGroupedBackground),
                cardBg: dark ? Color(UIColor.secondarySystemGroupedBackground) : Color(UIColor.secondarySystemGroupedBackground),
                subtleText: Color.secondary,
                border: Color(UIColor.separator)
            )
        }
    }
}

extension ThemeMode {
    var colorScheme: ColorScheme? {
        switch self {
        case .auto: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}
