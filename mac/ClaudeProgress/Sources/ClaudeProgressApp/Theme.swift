import SwiftUI
import ProgressCore

// The "Normal" theme (spec 3.2).

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

enum Theme {
    static let bg1 = Color(hex: 0x242220, alpha: 0.96)
    static let bg2 = Color(hex: 0x1A1816, alpha: 0.96)
    static let border = Color(hex: 0xFFFFFF, alpha: 0.20)
    static let glow = Color(hex: 0x000000, alpha: 0.45)
    static let card = Color(hex: 0xFFFFFF, alpha: 0.078)
    static let cardBorder = Color(hex: 0xFFFFFF, alpha: 0.12)
    static let track = Color(hex: 0xFFFFFF, alpha: 0.18)
    static let divider = Color(hex: 0xFFFFFF, alpha: 0.13)
    static let text = Color(hex: 0xFFFFFF)
    static let sub = Color(hex: 0xC8C3BC)
    static let muted = Color(hex: 0x8C867E)
    static let accent = Color(hex: 0xD97757)
    static let done = Color(hex: 0x7FB77E)
    static let fail = Color(hex: 0xE06C6C)
    static let wait = Color(hex: 0xE5B94E)
    static let waitBg = Color(hex: 0xE5B94E, alpha: 0.25)
    static let noticeBg = Color(hex: 0xE5B94E, alpha: 0.20)
    static let noticeText = Color(hex: 0xF2D58A)
    static let failBg = Color(hex: 0xE06C6C, alpha: 0.18)
    static let failText = Color(hex: 0xF59B9B)
    static let errorNoteBg = Color(hex: 0xE5B94E, alpha: 0.18)

    static func cat(_ c: Cat) -> Color {
        switch c {
        case .read: return Color(hex: 0x6FB3D2)
        case .edit: return Color(hex: 0x7FB77E)
        case .run: return Color(hex: 0xE5B94E)
        case .render: return Color(hex: 0xD97757)
        case .web: return Color(hex: 0xB48EDB)
        case .agent: return Color(hex: 0xE58FB4)
        case .other: return Color(hex: 0x9AA0A6)
        case .think: return Color(hex: 0x756F66)
        }
    }

    static func color(_ t: Tone) -> Color {
        switch t {
        case .text: return text
        case .sub: return sub
        case .muted: return muted
        case .accent: return accent
        case .done: return done
        case .fail: return fail
        case .wait: return wait
        case .failText: return failText
        case .noticeText: return noticeText
        case .cat(let c): return cat(c)
        }
    }

    // Layout constants (spec 3.1).
    static let contentWidth: CGFloat = 440
    static let miniWidth: CGFloat = 330
    static let margin: CGFloat = 14
    static let padH: CGFloat = 14
    static let padV: CGFloat = 12
    static let cardPadH: CGFloat = 12
    static let cardPadV: CGFloat = 10
    /// The segmented bar's width inside a card: 440 - 2 * 14 - 2 * 12.
    static let barWidth: CGFloat = 388
}
