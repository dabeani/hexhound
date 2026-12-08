// The look shared by the phone, Mac and Apple TV apps: colours, the SNR bands and the bars.
import SwiftUI
import UIKit

/// The SNR colour band: 0 no signal, 1 ≥ 5 dB, 2 ≥ -3, 3 ≥ -10, 4 below.
func snrBand(_ snr: Double?) -> Int {
    guard let s = snr else { return 0 }
    return s >= 5 ? 1 : s >= -3 ? 2 : s >= -10 ? 3 : 4
}

let bandColors = [
    UIColor(red: 0.290, green: 0.353, blue: 0.376, alpha: 1),   // #4a5a60 no signal
    UIColor(red: 0.000, green: 0.898, blue: 1.000, alpha: 1),   // #00e5ff strong, scope cyan
    UIColor(red: 0.651, green: 1.000, blue: 0.239, alpha: 1),   // #a6ff3d good, lime
    UIColor(red: 1.000, green: 0.702, blue: 0.000, alpha: 1),   // #ffb300 weak, amber
    UIColor(red: 1.000, green: 0.180, blue: 0.388, alpha: 1),   // #ff2e63 faint, hot red
]

func snrColor(_ snr: Double?) -> UIColor { bandColors[snrBand(snr)] }
func snrBandColor(_ band: Int) -> UIColor { bandColors[max(0, min(bandColors.count - 1, band))] }

enum Theme {
    static func hex(_ v: UInt32, _ a: Double = 1) -> Color {
        Color(.sRGB, red: Double(v >> 16 & 0xff) / 255, green: Double(v >> 8 & 0xff) / 255, blue: Double(v & 0xff) / 255, opacity: a)
    }
    /// One colour for the dark look (the radar scope at night) and one for the light look
    /// (the same hues, deep enough to read on white). Follows the app's appearance setting.
    static func dyn(_ dark: UInt32, _ light: UInt32, _ a: Double = 1) -> Color { Color(uiColor: dynUI(dark, light, a)) }
    static func dynUI(_ dark: UInt32, _ light: UInt32, _ a: Double = 1) -> UIColor {
        func ui(_ v: UInt32) -> UIColor {
            UIColor(red: CGFloat(v >> 16 & 0xff) / 255, green: CGFloat(v >> 8 & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: a)
        }
        let d = ui(dark), l = ui(light)
        return UIColor { $0.userInterfaceStyle == .light ? l : d }
    }
    static let bg = dyn(0x000000, 0xF2F5F6)
    static let card = dyn(0x0A161C, 0xFFFFFF)       // panel fill, a hint of cyan in the black
    static let raised = dyn(0x10232B, 0xFFFFFF)     // overlays (the "?" sheets): stands off the page
    static let accent = dyn(0x00E5FF, 0x007A8C)     // scope cyan
    static let line = dyn(0x00E5FF, 0x007A8C, 0.35) // panel outlines
    static let muted = dyn(0x86A3AD, 0x4E6670)      // phosphor grey
    static let ok = dyn(0xA6FF3D, 0x2E7D0F)         // lime
    static let amber = dyn(0xFFB300, 0x9A5B00)
    static let red = dyn(0xFF2E63, 0xC8103F)
    static let blue = dyn(0x8C7CFF, 0x5440D0)       // info, violet

    static func snr(_ s: Double?) -> Color { Color(uiColor: snrColor(s)) }

    /// Node dot colours by role (CoreScope's), and the colour of any other role.
    static let roleColors: [(role: String, hex: String)] = [
        ("repeater", "#D55E00"), ("companion", "#56B4E9"), ("room", "#009E73"), ("sensor", "#F0E442"),
    ]
    static let otherRoleHex = "#9E9E9E"
    static func roleUIColor(_ role: String) -> UIColor {
        let hex = roleColors.first { $0.role == role }?.hex ?? otherRoleHex
        let v = UInt32(hex.dropFirst(), radix: 16) ?? 0
        return UIColor(red: CGFloat(v >> 16 & 0xff) / 255, green: CGFloat(v >> 8 & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }
    static func role(_ r: String) -> Color { Color(uiColor: roleUIColor(r)) }

    /// Navigation and tab bars in the same style, set once at launch.
    @MainActor static func applyBars() {
        #if os(iOS)
        let cyan = dynUI(0x00E5FF, 0x007A8C), grey = dynUI(0x86A3AD, 0x4E6670)
        func mono(_ style: UIFont.TextStyle, _ w: UIFont.Weight) -> UIFont {
            UIFont.monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: style).pointSize, weight: w)
        }
        // Titles only: a custom bar appearance hides the large title on iOS 26.
        UINavigationBar.appearance().titleTextAttributes = [.foregroundColor: cyan, .font: mono(.headline, .semibold)]
        UINavigationBar.appearance().largeTitleTextAttributes = [.foregroundColor: cyan, .font: mono(.largeTitle, .bold)]

        let tab = UITabBarAppearance()
        tab.configureWithOpaqueBackground()
        tab.backgroundColor = dynUI(0x000000, 0xF2F5F6)
        tab.shadowColor = dynUI(0x00E5FF, 0x007A8C, 0.35)
        for item in [tab.stackedLayoutAppearance, tab.inlineLayoutAppearance, tab.compactInlineLayoutAppearance] {
            item.normal.iconColor = grey
            item.normal.titleTextAttributes = [.foregroundColor: grey, .font: mono(.caption2, .regular)]
            item.selected.iconColor = cyan
            item.selected.titleTextAttributes = [.foregroundColor: cyan, .font: mono(.caption2, .semibold)]
        }
        UITabBar.appearance().standardAppearance = tab
        UITabBar.appearance().scrollEdgeAppearance = tab
        #endif
    }
}

/// The app's look (Settings › Appearance). Dark unless chosen otherwise.
enum Appearance: String, CaseIterable, Identifiable {
    case dark, light, system
    var id: String { rawValue }
    var titleKey: String { "set.appearance." + rawValue }
    var style: UIUserInterfaceStyle { switch self { case .dark: .dark; case .light: .light; case .system: .unspecified } }
    var scheme: ColorScheme? { switch self { case .dark: .dark; case .light: .light; case .system: nil } }
}
