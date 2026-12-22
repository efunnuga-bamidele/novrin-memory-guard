import MemoryCore
import SwiftUI

/// How full memory is, on a glass ball that takes the colour of the pressure. Each new reading sends out a ring of light:
/// one while memory is calm, three when it is nearly full. Between readings it is still.
struct MemoryGauge: View {
    let page: MemoryPage
    @State private var isHere = false
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduced
    private let turn = 0.75

    var body: some View {
        let tone = MemoryLook.colour(page).color, isCalm = page.gaugeTone == .ok
        ZStack {
            if !reduced { rings(tone) }
            Circle().fill(RadialGradient(colors: [tone.opacity(0.5), tone.opacity(0)], center: .center, startRadius: 60, endRadius: 128)).padding(-26)
            Group {
                arc(1).stroke(.white.opacity(0.22), style: stroke)
                arc(isHere ? page.usedShare : 0).stroke(tone, style: stroke).shadow(color: tone.opacity(0.7), radius: 6)
            }
            .rotationEffect(.degrees(135)).padding(6)
            Circle().fill(LinearGradient(colors: [isCalm ? theme.accent.color : tone, theme.glow.color, theme.deep.color], startPoint: UnitPoint(x: 0.2, y: -0.15), endPoint: UnitPoint(x: 0.8, y: 1.05)))
                .overlay { Circle().fill(RadialGradient(colors: [tone.opacity(0.55), tone.opacity(0)], center: UnitPoint(x: 0.5, y: 1.05), startRadius: 0, endRadius: 80)) }
                .overlay { Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.9), .white.opacity(0.05), .white.opacity(0.35)], startPoint: .top, endPoint: .bottom), lineWidth: 1.2) }
                .shadow(color: theme.deep.color.opacity(0.7), radius: 16, y: 10).padding(28)
            VStack(spacing: 0) {
                Text("\(page.usedPercent)%").font(.system(size: 44, weight: .light, design: .rounded)).monospacedDigit().contentTransition(.numericText(value: Double(page.usedPercent)))
                Text("used").font(Type.strong)
            }
            .shadow(color: theme.deep.color.opacity(0.8), radius: 4, y: 1)
        }
        .frame(width: 206, height: 206)
        .onAppear { withAnimation(reduced ? nil : .spring(response: 1.1, dampingFraction: 0.8).delay(0.2)) { isHere = true } }
        .accessibilityElement().accessibilityLabel("\(page.usedPercent)% of memory in use")
    }
    private var stroke: StrokeStyle { StrokeStyle(lineWidth: 11, dash: [3.2, 4.4]) }
    private func arc(_ share: Double) -> some Shape { Circle().trim(from: 0, to: turn * min(1, max(0, share))) }
    private func rings(_ tone: Color) -> some View {
        let count = switch page.level { case .ok: 1; case .mild: 2; case .high: 3 }
        return ForEach(0..<count, id: \.self) { n in
            Circle().stroke(tone, lineWidth: 2)
                .keyframeAnimator(initialValue: 1.0, trigger: page.time) { ring, far in ring.scaleEffect(0.96 + 0.32 * far).opacity(0.7 * (1 - far)) } keyframes: { _ in
                    MoveKeyframe(1); LinearKeyframe(1, duration: 0.01 + Double(n) * 0.35); MoveKeyframe(0); CubicKeyframe(1, duration: 1.4)
                }
        }
    }
}
