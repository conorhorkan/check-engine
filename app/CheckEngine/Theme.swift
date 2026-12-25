import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }
}

/// The dark "Club" palette from the design demo. There is no light mode.
enum Theme {
    static let bg = Color(hex: 0x302e2b)
    static let card = Color(hex: 0x262421)
    static let card2 = Color(hex: 0x3a3834)
    static let line = Color(hex: 0x3d3a36)
    static let green = Color(hex: 0x81b64c)
    static let red = Color(hex: 0xe5685c)
    static let amber = Color(hex: 0xf7a823)
    static let muted = Color(hex: 0xbebdb9)
    static let dim = Color(hex: 0x8a877f)
    static let flapCell = Color(hex: 0x1a1917)
    static let winBg = Color(hex: 0x33402a)
    static let winInk = Color(hex: 0xcfe7b4)
    static let lossBg = Color(hex: 0x4a2b27)

    static func title(_ size: CGFloat = 30) -> AppFont { .app(size: size, weight: .medium, design: .serif) }
    static let label = AppFont.app(size: 11, weight: .heavy)
}

/// Text that follows the iPhone's text size setting. It never gets smaller than designed, and `MainView` caps how far it grows
/// so the boards still fit. Flaps and the letters on the board keep their size: they're drawn to fit.
struct AppFont {
    var size: CGFloat, weight: Font.Weight, design: Font.Design, digits = false, mono = false
    static func app(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> AppFont { .init(size: size, weight: weight, design: design) }
    func monospacedDigit() -> AppFont { var f = self; f.digits = true; return f }

    func monospaced() -> AppFont { var f = self; f.mono = true; return f }

    static let largest = DynamicTypeSize.xxxLarge
    /// Big titles grow less than small text, as in Apple's own styles.
    static func scaled(_ size: CGFloat, _ type: DynamicTypeSize) -> CGFloat {
        let t = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(min(type, largest)))
        return max(size, UIFontMetrics(forTextStyle: size >= 20 ? .title1 : .body).scaledValue(for: size, compatibleWith: t))
    }
}
private struct ScaledText: ViewModifier {
    let font: AppFont
    @Environment(\.dynamicTypeSize) private var type
    func body(content: Content) -> some View {
        let f = Font.system(size: AppFont.scaled(font.size, type), weight: font.weight, design: font.mono ? .monospaced : font.design)
        content.font(font.digits ? f.monospacedDigit() : f)
    }
}
extension View {
    func font(_ f: AppFont) -> some View { modifier(ScaledText(font: f)) }
}

/// Small caps-style section label, e.g. "LAST 7 DAYS".
struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text).font(Theme.label).tracking(1).foregroundStyle(Theme.muted)
    }
}
