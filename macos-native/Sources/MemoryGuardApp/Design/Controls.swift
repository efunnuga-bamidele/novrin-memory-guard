import SwiftUI

/// The glass that tiles and panels are made of: tinted light, a bright upper edge and a soft shadow.
struct GlassPanel: ViewModifier {
    var radius = Space.tileRadius
    var lift = 0.0
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.theme) private var theme
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous), strong = contrast == .increased
        content
            .background {
                ZStack {
                    if opaque || strong { shape.fill(theme.deep.color) }
                    shape.fill(LinearGradient(colors: [.white.opacity(0.17 + 0.05 * lift), .white.opacity(0.06 + 0.03 * lift)], startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                .shadow(color: theme.deep.color.opacity(0.35 + 0.15 * lift), radius: 14 + 8 * lift, y: 8 + 4 * lift)
            }
            .overlay { shape.strokeBorder(LinearGradient(colors: [.white.opacity(strong ? 1 : 0.42), .white.opacity(strong ? 0.8 : 0.1)], startPoint: .top, endPoint: .bottom)) }
    }
}
extension View { func glassPanel(radius: Double = Space.tileRadius, lift: Double = 0) -> some View { modifier(GlassPanel(radius: radius, lift: lift)) } }

/// The small button on tiles and notices.
struct ChipButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Chip(configuration: configuration) }
    private struct Chip: View {
        let configuration: Configuration
        @State private var isOver = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduced
        @Environment(\.colorSchemeContrast) private var contrast
        var body: some View {
            configuration.label.font(Type.strong).lineLimit(1).foregroundStyle(.white)
                .padding(.horizontal, Space.m).frame(height: 30)
                .background(.white.opacity(isOver ? 0.3 : 0.18), in: .capsule)
                .overlay { Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(contrast == .increased ? 1 : 0.45), .white.opacity(contrast == .increased ? 1 : 0.08)], startPoint: .top, endPoint: .bottom)) }
                .contentShape(.capsule)
                .scaleEffect(configuration.isPressed && !reduced ? 0.94 : 1).opacity(isEnabled ? 1 : 0.45)
                .animation(Motion.press(reduced), value: configuration.isPressed).animation(.easeOut(duration: 0.15), value: isOver)
                .onHover { isOver = $0 }
        }
    }
}

/// The filled button that acts on a list, in the section's colour.
struct FilledButtonStyle: ButtonStyle {
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduced
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Type.strong).foregroundStyle(.white).padding(.horizontal, Space.l).frame(height: 34)
            .background(LinearGradient(colors: [theme.glow.color, theme.base.color], startPoint: .top, endPoint: .bottom), in: .rect(cornerRadius: 10, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(LinearGradient(colors: [.white.opacity(0.5), .clear], startPoint: .top, endPoint: .bottom)) }
            .opacity(isEnabled ? 1 : 0.4).scaleEffect(configuration.isPressed && !reduced ? 0.96 : 1)
            .animation(Motion.press(reduced), value: configuration.isPressed)
    }
}

/// A tick box that fills with a spring. On glass it is white; on a light page it takes the section's colour.
struct TickStyle: ToggleStyle {
    var onLight = false
    /// Off, but something inside is ticked: a dash.
    var isMixed = false
    func makeBody(configuration: Configuration) -> some View { Tick(configuration: configuration, onLight: onLight, isMixed: isMixed) }
    private struct Tick: View {
        let configuration: Configuration, onLight: Bool, isMixed: Bool
        @Environment(\.theme) private var theme
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduced
        var body: some View {
            Button { configuration.isOn.toggle() } label: {
                HStack(spacing: Space.s) {
                    let on = configuration.isOn || isMixed, shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
                    ZStack {
                        shape.strokeBorder(onLight ? theme.glow.color.opacity(0.75) : .white.opacity(0.75), lineWidth: 1.5)
                        shape.fill(onLight ? theme.glow.color : .white).scaleEffect(on || reduced ? 1 : 0.3).opacity(on ? 1 : 0)
                        Image(systemName: isMixed && !configuration.isOn ? "minus" : "checkmark").font(.system(size: 10.5, weight: .heavy)).foregroundStyle(onLight ? .white : theme.base.color)
                            .scaleEffect(on || reduced ? 1 : 0.2).opacity(on ? 1 : 0)
                    }
                    .frame(width: 19, height: 19).animation(Motion.press(reduced), value: on)
                    configuration.label
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain).opacity(isEnabled ? 1 : 0.35)
            .accessibilityAddTraits(.isToggle).accessibilityValue(configuration.isOn ? "On" : isMixed ? "Partly" : "Off")
        }
    }
}

/// The big round button at the bottom of a section, with its light and its progress ring.
struct RoundButton: View {
    let title: String, isRunning: Bool, fraction: Double?, isEnabled: Bool, action: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        ZStack {
            RingLight(theme: theme, isRunning: isRunning, fraction: fraction, reduced: reduced).accessibilityHidden(true)
            Button(action: action) { Text(title).contentTransition(.opacity) }
                .buttonStyle(Face()).disabled(!isEnabled).padding(8)
                .accessibilityValue(isRunning ? fraction.map { "\(Int($0 * 100)) percent" } ?? "Working" : "")
        }
        .frame(width: Space.roundButton, height: Space.roundButton)
    }
    private struct Face: ButtonStyle {
        @Environment(\.theme) private var theme
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduced
        @State private var isOver = false
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.font(.system(size: 16, weight: .semibold)).foregroundStyle(.white).shadow(color: theme.deep.color.opacity(0.6), radius: 2, y: 1)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    Circle().fill(LinearGradient(colors: [theme.glow.color, theme.base.color], startPoint: .top, endPoint: .bottom))
                    Circle().fill(RadialGradient(colors: [theme.accent.color.opacity(isOver ? 0.85 : 0.6), theme.accent.color.opacity(0)], center: UnitPoint(x: 0.5, y: 0), startRadius: 0, endRadius: 58))
                    Circle().fill(RadialGradient(colors: [theme.accent.color.opacity(0.35), theme.accent.color.opacity(0)], center: UnitPoint(x: 0.5, y: 1.05), startRadius: 0, endRadius: 40))
                    Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.85), .white.opacity(0.05), .white.opacity(0.3)], startPoint: .top, endPoint: .bottom), lineWidth: 1.2)
                }
                .shadow(color: theme.deep.color.opacity(0.5), radius: 10, y: 6)
                .contentShape(.circle).saturation(isEnabled ? 1 : 0.4).opacity(isEnabled ? 1 : 0.75)
                .scaleEffect(reduced || !isEnabled ? 1 : configuration.isPressed ? 0.92 : isOver ? 1.04 : 1)
                .animation(Motion.press(reduced), value: configuration.isPressed).animation(Motion.press(reduced), value: isOver)
                .onHover { isOver = $0 }
        }
    }
}

/// A size that counts up once when it appears.
struct CountingSize: View {
    let bytes: Int
    let text: (Int) -> String
    @State private var shown = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        Counter(value: reduced ? Double(bytes) : shown, text: text).accessibilityElement().accessibilityLabel(text(bytes))
            .onAppear { withAnimation(.easeOut(duration: 1)) { shown = Double(bytes) } }
    }
    private struct Counter: View, @MainActor Animatable {
        var value: Double
        let text: (Int) -> String
        var animatableData: Double { get { value } set { value = newValue } }
        var body: some View { Text(text(Int(value))) }
    }
}

/// Lets something rise into place after the ones before it.
struct Arrival: ViewModifier {
    let index: Int
    @State private var isHere = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    func body(content: Content) -> some View {
        content.opacity(isHere ? 1 : 0).offset(y: isHere || reduced ? 0 : 36).scaleEffect(isHere || reduced ? 1 : 0.95)
            .onAppear { withAnimation(reduced ? .easeOut(duration: 0.2) : Motion.arrive(index)) { isHere = true } }
    }
}
extension View { func arrives(_ index: Int) -> some View { modifier(Arrival(index: index)) } }

/// Puts views in lines and starts a new line when one is full.
struct Flow: Layout {
    var spacing = Space.s
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let spots = spots(proposal.width ?? .infinity, subviews)
        return CGSize(width: spots.map(\.maxX).max() ?? 0, height: spots.map(\.maxY).max() ?? 0)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, spot) in zip(subviews, spots(bounds.width, subviews)) { view.place(at: CGPoint(x: bounds.minX + spot.minX, y: bounds.minY + spot.minY), proposal: ProposedViewSize(spot.size)) }
    }
    private func spots(_ width: Double, _ subviews: Subviews) -> [CGRect] {
        var x = 0.0, y = 0.0, line = 0.0
        return subviews.map { view in
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += line + spacing; line = 0 }
            defer { x += size.width + spacing; line = max(line, size.height) }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}
