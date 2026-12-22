import MemoryCore
import SwiftUI

/// The highest use of memory in each four hours of the last week. The pointer or the arrow keys give the value of one slice.
struct MemoryChart: View {
    let trend: [Double?], now: Date
    @State private var picked: Int?
    @State private var isDrawn = false
    @FocusState private var isFocused: Bool
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduced
    private let left = 40.0, bottom = 22.0

    var body: some View {
        let slices = trend.indices.filter { trend[$0] != nil }
        VStack(alignment: .leading, spacing: Space.l) {
            Text(picked.map { MemoryLook.reading($0, trend, ending: now) } ?? "Highest use in each four hours").font(Type.body).monospacedDigit().softText()
            GeometryReader { room in
                let plot = CGSize(width: max(1, room.size.width - left), height: max(1, room.size.height - bottom))
                ZStack(alignment: .topLeading) {
                    ForEach([1.0, 0.5, 0], id: \.self) { share in
                        Text("\(Int(share * 100))%").font(Type.small).softText().monospacedDigit().fixedSize().frame(width: left - 8, alignment: .trailing).position(x: (left - 8) / 2, y: plot.height * (1 - share))
                        Rectangle().fill(.white.opacity(share == 0 ? 0.35 : 0.14)).frame(width: plot.width, height: 1).offset(x: left, y: plot.height * (1 - share))
                    }
                    ForEach(MemoryLook.days(ending: now), id: \.start) { day in
                        Text(day.name).font(Type.small).softText().fixedSize().position(x: left + plot.width * day.middle, y: plot.height + 14)
                        if day.start > 0 { Rectangle().fill(.white.opacity(0.08)).frame(width: 1, height: plot.height).offset(x: left + plot.width * day.start) }
                    }
                    ZStack {
                        Trace(values: Samples(trend), runs: MemoryLook.runs(trend), isFilled: true).fill(LinearGradient(colors: [theme.accent.color.opacity(0.5), theme.accent.color.opacity(0.04)], startPoint: .top, endPoint: .bottom))
                        Trace(values: Samples(trend), runs: MemoryLook.runs(trend), isFilled: false).stroke(theme.accent.color, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    }
                    .frame(width: plot.width, height: plot.height)
                    .mask(alignment: .leading) { Rectangle().padding(-4).frame(width: isDrawn ? plot.width : 0) }
                    .offset(x: left)
                    if let picked, trend.indices.contains(picked), let share = trend[picked] {
                        let x = left + plot.width * MemoryLook.middle(picked, trend.count)
                        Rectangle().fill(.white.opacity(0.6)).frame(width: 1, height: plot.height).offset(x: x - 0.5)
                        Circle().fill(.white).frame(width: 10, height: 10).overlay { Circle().stroke(theme.base.color, lineWidth: 2) }.position(x: x, y: plot.height * (1 - share))
                    }
                }
                .contentShape(.rect)
                .onContinuousHover { phase in
                    if case .active(let at) = phase { picked = MemoryLook.nearest(trend, to: (at.x - left) / plot.width) } else { picked = nil }
                }
            }
        }
        .overlay { if slices.isEmpty { Text("No readings yet").font(Type.body).softText() } }
        .padding(6).overlay { if isFocused { RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(.white.opacity(0.8), lineWidth: 2) } }.padding(-6)
        .focusable(!slices.isEmpty).focusEffectDisabled().focused($isFocused)
        .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { step(slices, $0.key == .leftArrow ? -1 : 1); return .handled }
        .onChange(of: isFocused) { picked = isFocused ? picked ?? slices.last : nil }
        .onAppear { withAnimation(reduced ? nil : .easeOut(duration: 1.1).delay(0.35)) { isDrawn = true } }
        .accessibilityElement().accessibilityLabel("Memory use over the last 7 days")
        .accessibilityValue((picked ?? slices.last).map { MemoryLook.reading($0, trend, ending: now) } ?? "No readings yet")
        .accessibilityAdjustableAction { step(slices, $0 == .decrement ? -1 : 1) }
    }
    private func step(_ slices: [Int], _ by: Int) { picked = Look.next(slices, after: picked ?? slices.last, by: by) }
}

/// The trend's numbers, so that a new reading moves the line instead of replacing it.
private struct Samples: VectorArithmetic {
    var all: [Double]
    init(_ trend: [Double?]) { all = trend.map { $0 ?? 0 } }
    static var zero: Samples { Samples([]) }
    private static func join(_ a: Samples, _ b: Samples, _ how: (Double, Double) -> Double) -> Samples {
        Samples((0..<max(a.all.count, b.all.count)).map { how($0 < a.all.count ? a.all[$0] : 0, $0 < b.all.count ? b.all[$0] : 0) })
    }
    static func + (a: Samples, b: Samples) -> Samples { join(a, b, +) }
    static func - (a: Samples, b: Samples) -> Samples { join(a, b, -) }
    mutating func scale(by k: Double) { all = all.map { $0 * k } }
    var magnitudeSquared: Double { all.reduce(0) { $0 + $1 * $1 } }
}
private struct Trace: Shape {
    var values: Samples
    let runs: [Range<Int>], isFilled: Bool
    var animatableData: Samples { get { values } set { values = newValue } }
    func path(in box: CGRect) -> Path {
        Path { path in
            for run in runs {
                var points = run.filter { $0 < values.all.count }.map { CGPoint(x: box.width * MemoryLook.middle($0, values.all.count), y: box.height * (1 - values.all[$0])) }
                guard let first = points.first else { continue }
                if points.count == 1 { points = [CGPoint(x: first.x - 3, y: first.y), CGPoint(x: first.x + 3, y: first.y)] } // one reading is a short dash
                if isFilled { points = [CGPoint(x: points[0].x, y: box.height)] + points + [CGPoint(x: points.last!.x, y: box.height)] }
                path.addLines(points)
                if isFilled { path.closeSubpath() }
            }
        }
    }
}
