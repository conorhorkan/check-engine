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

    static func title(_ size: CGFloat = 30) -> Font { .system(size: size, weight: .medium, design: .serif) }
    static let label = Font.system(size: 11, weight: .heavy)
}

/// Small caps-style section label, e.g. "LAST 7 DAYS".
struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text).font(Theme.label).tracking(1).foregroundStyle(Theme.muted)
    }
}
