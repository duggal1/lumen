import SwiftUI
import AppKit

extension Color {
    /// Dynamic sRGB token (never Display P3: it shifts the accent).
    init(light: UInt32, dark: UInt32, darkAlpha: Double = 1) {
        self.init(nsColor: NSColor(name: nil) { ap in
            let isDark = ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua, h = isDark ? dark : light
            return NSColor(srgbRed: CGFloat((h >> 16) & 255) / 255, green: CGFloat((h >> 8) & 255) / 255, blue: CGFloat(h & 255) / 255,
                           alpha: isDark ? darkAlpha : 1)
        })
    }
    init(hex: UInt32) { self.init(light: hex, dark: hex) }
    init(washLight: Double, washDark: Double) {
        self.init(nsColor: NSColor(name: nil) { ap in
            ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 1, alpha: washDark) : NSColor(white: 0, alpha: washLight)
        })
    }
    init(scrim scr: Double, dark: Double) {
        self.init(nsColor: NSColor(name: nil) { ap in
            NSColor(white: 0, alpha: ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : scr)
        })
    }
}

enum AppKitToken {
    /// The same blue accent as `Tok.accent`, for the few AppKit `draw(_:)`
    /// paths (area brackets) that cannot use a SwiftUI `Color`.
    static let accent = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 70 / 255, green: 164 / 255, blue: 255 / 255, alpha: 1)
            : NSColor(srgbRed: 0 / 255, green: 103 / 255, blue: 213 / 255, alpha: 1)
    }
}

/// Lumen design tokens. Identity (readme "Design language"): neutral black,
/// bright blue and light blue. Surfaces separate by one luminance step; no hex
/// outside this file. The timeline accent is the bright-blue accent itself —
/// never signal orange — so actions, selection and timeline read as one hue.
enum Tok {
    // Surfaces: the dark ladder is pitch black chrome on neutral steps —
    // bg #000 (canvas), card neutral-950 #0A0A0A, select/track neutral-925
    // #101010, control neutral-900 #171717. Light stays neutral paper.
    static let bg = Color(light: 0xF4F4F4, dark: 0x000000)
    static let surface = Color(light: 0xFFFFFF, dark: 0x0A0A0A)
    static let well = Color(light: 0xEDEDED, dark: 0x101010)
    static let control = Color(light: 0xEBEBEB, dark: 0x171717)
    static let controlHover = Color(light: 0xE3E3E3, dark: 0x1F1F1F)
    static let controlPressed = Color(light: 0xDADADA, dark: 0x282828)
    static let field = Color(light: 0xEAEAEA, dark: 0x0A0A0A)
    static let fieldHover = Color(light: 0xE3E3E3, dark: 0x101010)
    static let island = Color(hex: 0x000000)
    // text
    static let text = Color(light: 0x0A0A0A, dark: 0xFAFAFA)
    static let text2 = Color(light: 0x666666, dark: 0xA3A3A3)
    static let textAction = Color(light: 0x2E2E2E, dark: 0xE5E5E5)
    static let floatingText = Color(light: 0x0A0A0A, dark: 0xFAFAFA)
    // Blue accents identify actions and selection on neutral surfaces.
    static let action = Color(light: 0x0067D5, dark: 0x46A4FF)
    static let accent = Color(light: 0x0067D5, dark: 0x46A4FF)
    static let timelineAccent = Color(light: 0x0067D5, dark: 0x46A4FF)
    static let selection = Color(light: 0x0067D5, dark: 0x46A4FF)
    static let accentHover = Color(light: 0x0055B5, dark: 0x80C4FF)
    static let accentPressed = Color(light: 0x004B9E, dark: 0x1688FF)
    static let accentText = Color(light: 0x0057B8, dark: 0xA7DFFF)
    static let accentSoft = Color(light: 0xE3F2FF, dark: 0x1688FF, darkAlpha: 0.17)
    static let accentFill = Color(light: 0xC7E7FF, dark: 0x1688FF, darkAlpha: 0.50)
    static let activity = Color(hex: 0x1688FF)
    static let onAccent = Color(hex: 0x0A0A0A)     // near-black against the bright accent
    // Timeline lanes. One hue only: auto zoom, manual taps and click ticks
    // are steps of the same bright-blue ramp as the accent, never orange.
    static let zoom = timelineAccent
    static let zoomSoft = Color(light: 0xE3F2FF, dark: 0x1688FF, darkAlpha: 0.17)
    static let zoomText = Color(light: 0x0057B8, dark: 0xA7DFFF)
    static let tap = Ramp.blue[4]
    static let tapSoft = Color(light: 0xE3F2FF, dark: 0x1688FF, darkAlpha: 0.50)
    static let tapText = Ramp.blue[4]
    // status, diff
    static let statusOK = Color(light: 0x16A34A, dark: 0x4ADE80)
    static let statusBad = Color(light: 0xE11D48, dark: 0xFB7185)   // rose, never red
    static let diffStrong = Color(light: 0x0067D5, dark: 0x46A4FF)
    static let diffSoft = Color(light: 0xE3F2FF, dark: 0x10365A)
    static let diffInk = Color(light: 0x0A0A0A, dark: 0xFFFFFF)
    // alpha washes, scrims (translucent backdrops only)
    static let wash = Color(washLight: 0.05, washDark: 0.07)
    static let washStrong = Color(washLight: 0.09, washDark: 0.12)
    static let floatingWashOpacity = 0.48
    static let floatingRest = surface.opacity(0.08)
    static let floatingHover = surface.opacity(0.16)
    static let floatingSelected = surface.opacity(0.25)
    static let floatingSelectedHover = surface.opacity(0.33)
    static let modalScrim = Color(scrim: 0.28, dark: 0.55)
    static let scrim = Color(hex: 0x000000).opacity(0.18)
}

enum Ramp {   // rest, dust, quiet, body, tip
    static let blue: [Color] = [
        Color(light: 0xE9E9E9, dark: 0x101010), Color(light: 0xE3F2FF, dark: 0x10365A),
        Color(light: 0xA7DFFF, dark: 0x1765A4), Color(light: 0x0067D5, dark: 0x46A4FF),
        Color(light: 0x004B9E, dark: 0xA7DFFF)]
    /// Legacy name kept for strip consumers (StripInk) outside the token file.
    /// Its values ARE the blue ramp: the timeline identity is bright blue,
    /// so this alias must never diverge from `blue` again.
    static let orange: [Color] = blue
    /// Recording activity. Zero activity is a gap, never a colour.
    static let heat: [Color] = [
        Color(light: 0x0067D5, dark: 0x1688FF), Color(light: 0x1688FF, dark: 0x46A4FF),
        Color(light: 0x46A4FF, dark: 0x80C4FF), Color(light: 0x80C4FF, dark: 0xA7DFFF)]
    static let o = blue
}

/// One UI face, two weights. Tracking belongs at the call site so text stays selectable.
enum AppType {
    static let caption = Font.system(size: 12, weight: .regular)
    static let body = Font.system(size: 13, weight: .regular)
    static let label = Font.system(size: 13, weight: .medium)
    static let reading = Font.system(size: 15, weight: .regular)
    static let title = Font.system(size: 15, weight: .medium)
    static let metric = Font.system(size: 28, weight: .medium).monospacedDigit()
    static let mono = Font.system(size: 12, design: .monospaced)
    static let mono13 = Font.system(size: 13, design: .monospaced)
    /// Bare SF Symbols at the 14 pt row size (DESIGN.md §5).
    static let glyph = Font.system(size: 14, weight: .regular)
    static let page = Font.system(size: 28, design: .serif).italic()
    static let onboarding = Font.system(size: 40, design: .serif).italic()
}

/// 4 pt grid. Anything else needs a written reason.
enum Space {
    static let s1: CGFloat = 4, s2: CGFloat = 8, s3: CGFloat = 12, s4: CGFloat = 16
    static let s5: CGFloat = 20, s6: CGFloat = 24, s8: CGFloat = 32, s12: CGFloat = 48, s16: CGFloat = 64
}

enum Radius {
    static let card: CGFloat = 16, nested: CGFloat = 12, field: CGFloat = 8
    static let chip: CGFloat = 6, menu: CGFloat = 12, menuRow: CGFloat = 8
}

public enum Metrics {
    public static let pagePad: CGFloat = 32, sectionGap: CGFloat = 32, cardPad: CGFloat = 20
    public static let pageBar: CGFloat = 52, sidebar: CGFloat = 220, inspector: CGFloat = 320
    public static let timeline: CGFloat = 184, wide: CGFloat = 960, settings: CGFloat = 640
    public static let listPane: CGFloat = 320, windowW: CGFloat = 1280, windowH: CGFloat = 820
    public static let minW: CGFloat = 960, minH: CGFloat = 640
}

/// Whole device pixels at 1x, 2x and 3x. A half-pixel edge is a bug.
enum Pixel {
    static func snap(_ v: CGFloat) -> CGFloat { (v * 2).rounded() / 2 }
    static func snapEven(_ v: CGFloat) -> CGFloat { (v / 2).rounded() * 2 }
    static func cell(_ v: CGFloat) -> CGFloat { max(1, v.rounded()) }
}

enum Motion {
    static func spring(_ duration: Double) -> Animation { .smooth(duration: duration, extraBounce: 0) }
    static let hoverIn = spring(0.13)
    static let hoverOut = spring(0.20)
    static let press = spring(0.10)
    static let release = spring(0.20)
    static let selection = spring(0.20)
    static let route = spring(0.18)
    static let slide = spring(0.28)
    static let menuOpen = Animation.smooth(duration: 0.20)
    static let menuClose = Animation.easeOut(duration: 0.12)
    static let menuHighlight = Animation.smooth(duration: 0.18)
    static let floatingHighlight = Animation.smooth(duration: 0.28)
    static let floatingTransition = Animation.smooth(duration: 0.32)
    static let toggle = spring(0.22)
    static let settle = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.28)
}

extension View {
    func card(padding: CGFloat = Metrics.cardPad) -> some View {
        self.frame(maxWidth: .infinity, alignment: .leading).padding(padding).background(RoundedRectangle(cornerRadius: Radius.card).fill(Tok.surface))
    }
}
