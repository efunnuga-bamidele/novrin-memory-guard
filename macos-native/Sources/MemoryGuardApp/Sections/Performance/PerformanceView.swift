import CareCore
import CareScanners
import SwiftUI

/// The results of Performance: the switches for what starts in the background, the login items, and the upkeep tasks.
struct PerformanceView: View {
    let result: CareResult, model: CareModel
    @State private var showsSystem = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let items = result.items(["agents"]).compactMap { item in (item.meta as? BackgroundItem).map { Entry(id: item.id, name: item.name, item: $0) } }
        let own = items.filter { !$0.item.isSystem }, system = items.filter(\.item.isSystem)
        VStack(alignment: .leading, spacing: 30) {
            VStack(alignment: .leading, spacing: Space.m) {
                heading(items.isEmpty ? "Background items" : "Background items (\(items.count))", "Small programs that apps start for you. One you switch off stops now and stays off, unless its app turns it back on.")
                LazyVStack(spacing: 0) {
                    if own.isEmpty { Text(system.isEmpty ? BackgroundRow.none(result) : "None of your own.").font(Type.body).softText().frame(maxWidth: .infinity, minHeight: 54, alignment: .leading) }
                    rows(own)
                    if !system.isEmpty {
                        if !own.isEmpty { line }
                        Button { showsSystem.toggle() } label: {
                            HStack(spacing: Space.s) {
                                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).rotationEffect(.degrees(showsSystem ? 90 : 0))
                                Text("System items (\(system.count))").font(Type.strong)
                                Text("These are only listed.").font(Type.body).softText()
                                Spacer()
                            }
                            .frame(height: 46).contentShape(.rect)
                        }
                        .buttonStyle(.plain).accessibilityValue(showsSystem ? "Expanded" : "Collapsed")
                        if showsSystem { line; rows(system) }
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 4).glassPanel()
                .animation(Motion.slide(reduced), value: showsSystem)
                login
            }
            .arrives(1)
            VStack(alignment: .leading, spacing: Space.m) {
                heading("Upkeep", "None of these is needed day to day. Run one when you see the problem it describes.").arrives(2)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: Space.m)], spacing: Space.m) {
                    ForEach(Array(((result.data as? PerformanceData)?.tasks ?? []).enumerated()), id: \.element.id) { n, task in
                        TaskCard(task: task, run: model.performance.runs[task.id]) { Task { await model.run(task) } }.arrives(n + 3)
                    }
                }
            }
        }
    }
    private struct Entry: Identifiable { let id: ItemID, name: String, item: BackgroundItem }
    private var line: some View { Color.white.opacity(0.12).frame(height: 1) }

    private func heading(_ title: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(title).font(Type.tileTitle).accessibilityAddTraits(.isHeader)
            Text(sub).font(Type.body).softText().fixedSize(horizontal: false, vertical: true)
        }
    }
    private func rows(_ entries: [Entry]) -> some View {
        ForEach(entries) { entry in
            VStack(spacing: 0) {
                if entry.id != entries.first?.id { line }
                BackgroundItemRow(name: entry.name, item: entry.item, isWaiting: model.performance.waiting.contains(entry.item.label)) { on in
                    Task { await model.turn(entry.name, entry.item, on: on) }
                }
            }
        }
    }
    private var login: some View {
        HStack(spacing: Space.m) {
            Badge(symbol: "person.crop.circle")
            VStack(alignment: .leading, spacing: 2) {
                Text("Login items").font(Type.strong)
                Text("Apps that open when you log in. macOS keeps this list in System Settings.").font(Type.body).softText().fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Space.s)
            Button("Open Settings") { Task { await model.act(.performance, "openLoginItems") } }.buttonStyle(ChipButtonStyle()).accessibilityLabel("Open Settings, Login items")
        }
        .padding(.horizontal, 18).padding(.vertical, 12).glassPanel()
    }
}

private struct Badge: View {
    let symbol: String
    @Environment(\.theme) private var theme
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        Image(systemName: symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(theme.deep.color).frame(width: 36, height: 36)
            .background(LinearGradient(colors: [theme.accent.color, theme.accent.color.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing), in: shape)
            .overlay { shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.9), .clear], startPoint: .top, endPoint: .bottom)) }
            .shadow(color: theme.deep.color.opacity(0.4), radius: 5, y: 3).accessibilityHidden(true)
    }
}

private struct BackgroundItemRow: View {
    let name: String, item: BackgroundItem, isWaiting: Bool, turn: (Bool) -> Void
    var body: some View {
        let under = name == item.label ? item.program : item.label
        HStack(spacing: Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(Type.strong)
                if !under.isEmpty { Text(under).font(Type.small).softText() }
            }
            .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading).help(item.program)
            if item.isMissing { Label("Its app is gone", systemImage: "exclamationmark.triangle.fill").font(Type.small.weight(.semibold)).foregroundStyle(.yellow).fixedSize() }
            if let fixed = BackgroundRow.fixed(item), !isWaiting {
                Text(fixed).font(Type.body).softText().fixedSize()
            } else {
                Text(BackgroundRow.state(item, isWaiting: isWaiting)).font(Type.body).softText().fixedSize().contentTransition(.opacity)
                ZStack { if isWaiting { Spinner(color: CGColor(gray: 1, alpha: 1)).frame(width: 14, height: 14) } }.frame(width: 14)
                Toggle("Let \(name) run in the background", isOn: Binding(get: { item.isDisabled == false }, set: { turn($0) })).toggleStyle(SwitchStyle()).disabled(isWaiting)
            }
        }
        .frame(height: 54).accessibilityElement(children: .contain)
    }
}

/// Drawn here because the system's own switch moves on a click, before macOS has answered.
private struct SwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View { Switch(configuration: configuration) }
    private struct Switch: View {
        let configuration: Configuration
        @Environment(\.theme) private var theme
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduced
        var body: some View {
            let on = configuration.isOn
            Button { configuration.isOn.toggle() } label: {
                Capsule().fill(on ? theme.accent.color : .white.opacity(0.16)).strokeBorder(.white.opacity(on ? 0.6 : 0.5))
                    .overlay(alignment: on ? .trailing : .leading) { Circle().fill(on ? theme.deep.color : .white).padding(3) }
                    .frame(width: 40, height: 24).contentShape(.capsule).animation(Motion.press(reduced), value: on)
            }
            .buttonStyle(.plain).opacity(isEnabled ? 1 : 0.5)
            .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
        }
    }
}

private struct TaskCard: View {
    let task: UpkeepTask, run: PerformanceState.Run?, start: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    private static let symbols = ["dns": "network", "memory": "memorychip", "spotlight": "magnifyingglass", "quicklook": "eye", "openwith": "square.stack.3d.up", "snapshots": "clock.arrow.circlepath"]
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Badge(symbol: Self.symbols[task.id] ?? "wrench.adjustable")
                Text(task.name).font(.system(size: 15, weight: .semibold)).lineLimit(2).accessibilityAddTraits(.isHeader)
            }
            Text(task.why).font(Type.body).softText().lineLimit(3).fixedSize(horizontal: false, vertical: true).padding(.top, 10)
            Spacer(minLength: Space.s)
            if task.needsAdmin { Label("Asks for your password", systemImage: "lock.fill").font(Type.small).softText().padding(.bottom, Space.s) }
            HStack(spacing: Space.s) {
                status.font(Type.small.weight(.semibold)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading).transition(.opacity)
                Button("Run", action: start).buttonStyle(ChipButtonStyle()).disabled(run == .running)
                    .accessibilityLabel("Run: \(task.name)").accessibilityHint(task.needsAdmin ? "Asks for your password" : "")
            }
        }
        .padding(18).frame(maxWidth: .infinity).frame(height: 196).glassPanel()
        .animation(Motion.slide(reduced), value: run).accessibilityElement(children: .contain)
    }
    @ViewBuilder private var status: some View {
        switch run {
        case nil: Color.clear.frame(height: 1).accessibilityHidden(true)
        case .running: HStack(spacing: Space.s) { Spinner(color: CGColor(gray: 1, alpha: 1)).frame(width: 14, height: 14); Text("Running…") }
        case .done: Label("Done", systemImage: "checkmark.circle.fill")
        case .declined: Text("Not run").softText()
        case .failed(let why): Label(why, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
        }
    }
}
