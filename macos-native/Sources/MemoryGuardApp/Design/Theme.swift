import AppKit
import SwiftUI

/// The light of one section: `glow` fills the window, `base` and `deep` are what it falls off to, `accent` is the bright edge.
struct Theme: Equatable, Sendable {
    let glow, base, deep, accent: Hex

    static func of(_ id: SectionID) -> Theme {
        switch id {
        case .smart: Theme(glow: 0xA527C9, base: 0x4A149A, deep: 0x10063A, accent: 0xFF9DF2)
        case .cleanup: Theme(glow: 0x35873F, base: 0x1A5A33, deep: 0x0A2A1A, accent: 0xB6FF9A)
        case .protection: Theme(glow: 0xBC266C, base: 0x7C1650, deep: 0x35071F, accent: 0xFF9CCB)
        case .performance: Theme(glow: 0xBC5A15, base: 0x853010, deep: 0x3A1207, accent: 0xFFD67A)
        case .apps: Theme(glow: 0x2673CB, base: 0x1C3F9F, deep: 0x0B1746, accent: 0x9FDCFF)
        case .clutter: Theme(glow: 0x1F877D, base: 0x125862, deep: 0x072A35, accent: 0x9FFFF0)
        case .lens: Theme(glow: 0x6A3FE6, base: 0x3A1A9E, deep: 0x120738, accent: 0xC9B6FF)
        case .memory: Theme(glow: 0x3554D1, base: 0x1C2A7C, deep: 0x0A0E25, accent: 0xA5BDFF)
        }
    }
}

/// An sRGB colour, usable in SwiftUI and in layers.
struct Hex: Equatable, Sendable, ExpressibleByIntegerLiteral {
    let value: UInt32
    init(integerLiteral value: UInt32) { self.value = value }
    var color: Color { Color(cgColor: cg()) }
    func cg(_ alpha: Double = 1) -> CGColor {
        func part(_ shift: UInt32) -> Double { Double((value >> shift) & 0xFF) / 255 }
        return CGColor(srgbRed: part(16), green: part(8), blue: part(0), alpha: alpha)
    }
}

/// The type scale. Large text is light and tight; anything you act on is semibold.
enum Type {
    static let display = Font.system(size: 46, weight: .light)
    static let number = Font.system(size: 60, weight: .light, design: .rounded).monospacedDigit()
    static let headline = Font.system(size: 30, weight: .regular)
    static let tagline = Font.system(size: 18, weight: .light)
    static let tileTitle = Font.system(size: 20, weight: .semibold)
    static let feature = Font.system(size: 15, weight: .medium)
    static let body = Font.system(size: 13)
    static let strong = Font.system(size: 13, weight: .semibold)
    static let small = Font.system(size: 11.5)
}

enum Space {
    static let xs = 4.0, s = 8.0, m = 14.0, l = 20.0, xl = 32.0
    static let titlebar = 44.0, sidebar = 230.0, rail = 84.0
    static let roundButton = 100.0, underButton = 128.0
    static let tileRadius = 20.0
}

enum Motion {
    /// Things that travel: the sidebar, the selection, the review page.
    static func slide(_ reduced: Bool) -> Animation { reduced ? .easeInOut(duration: 0.2) : .spring(response: 0.5, dampingFraction: 0.84) }
    /// Things under the pointer.
    static func press(_ reduced: Bool) -> Animation { reduced ? .easeOut(duration: 0.1) : .spring(response: 0.3, dampingFraction: 0.58) }
    static func arrive(_ index: Int) -> Animation { .spring(response: 0.6, dampingFraction: 0.76).delay(0.08 + Double(index) * 0.06) }
    /// Pages go out of focus and the next one sharpens in. With Reduce Motion they only fade.
    static func page(_ reduced: Bool) -> AnyTransition {
        reduced ? .opacity : .asymmetric(insertion: .modifier(active: Focus(amount: 1), identity: Focus(amount: 0)).animation(.spring(response: 0.55, dampingFraction: 0.86).delay(0.1)),
                                         removal: .modifier(active: Focus(amount: 1), identity: Focus(amount: 0)).animation(.easeIn(duration: 0.18)))
    }
    private struct Focus: ViewModifier {
        let amount: Double
        func body(content: Content) -> some View { content.blur(radius: 14 * amount).opacity(1 - amount).scaleEffect(1 - 0.03 * amount) }
    }
}

extension EnvironmentValues { @Entry var theme = Theme.of(.smart) }

/// Secondary text on the coloured light: full white with Increase Contrast.
struct SoftText: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View { content.foregroundStyle(.white.opacity(contrast == .increased ? 1 : 0.8)) }
}
extension View { func softText() -> some View { modifier(SoftText()) } }
