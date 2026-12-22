import MemoryCore
import SwiftUI

@MainActor @Observable final class PopoverReadings { var now: Popover? }

struct PopoverView: View {
    let readings: PopoverReadings
    let open: (SectionID) -> Void
    @Environment(\.accessibilityReduceMotion) private var isCalm

    var body: some View {
        let now = readings.now
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Memory Guard").font(.title3.weight(.semibold))
                Text(now?.line ?? "Reading…").font(.callout).foregroundStyle(.secondary)
            }
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow { gauge("Memory", now?.memory, .pink); gauge("Processor", now?.processor, .yellow) }
                GridRow { gauge("Disk", now?.disk, .cyan); gauge("Battery", now?.battery, .green) }
            }
            HStack {
                Text("Network").foregroundStyle(.secondary)
                Spacer()
                Text("↓ \(now?.down ?? "–")").accessibilityLabel("Down \(now?.down ?? "–")")
                Text("↑ \(now?.up ?? "–")").accessibilityLabel("Up \(now?.up ?? "–")").frame(minWidth: 84, alignment: .trailing)
            }
            .font(.callout.monospacedDigit()).padding(.horizontal, 12).padding(.vertical, 9).background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 12))
            .padding(.top, -4)
            VStack(alignment: .leading, spacing: 6) {
                Text("Using the most memory").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                ForEach(Array((now?.top ?? []).enumerated()), id: \.offset) { _, row in
                    HStack { Text(row.name).lineLimit(1); Spacer(); Text(row.value).monospacedDigit().foregroundStyle(.secondary) }.font(.callout)
                }
            }
            HStack(spacing: 8) {
                Button { open(.smart) } label: { Text("Open Smart Care").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent).tint(.purple)
                Button("Memory") { open(.memory) }.buttonStyle(.bordered)
            }
            .controlSize(.large)
        }
        .padding(16).frame(width: 320)
        .animation(isCalm ? nil : .smooth(duration: 0.6), value: now)
    }

    private func gauge(_ title: String, _ gauge: Popover.Gauge?, _ tint: Color) -> some View {
        HStack(alignment: .top, spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Text(gauge?.value ?? "–").font(.title3.weight(.semibold).monospacedDigit()).contentTransition(.numericText())
                Text(gauge?.sub ?? " ").font(.caption2).foregroundStyle(.secondary)
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            ZStack {
                Circle().stroke(.quaternary, lineWidth: 5)
                if let share = gauge?.share {
                    Circle().trim(from: 0, to: min(1, max(0.001, share))).stroke(gauge?.warn == true ? Color.orange : tint, style: .init(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
            }
            .frame(width: 32, height: 32).accessibilityHidden(true)
        }
        .padding(12).background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}
