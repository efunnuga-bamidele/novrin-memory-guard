import MemoryCore
import SwiftUI

/// The Memory page: how memory is doing, the checks, the week, the apps, and the settings of the warnings.
struct MemoryPageView: View {
    let memory: MemoryModel, page: MemoryPage
    let say: (String) -> Void
    @State private var width = 1000.0
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let isWide = width > 900, tiles = page.tiles.filter { $0.id != .history }
        CentredScroll(bottom: Space.xl) {
            VStack(spacing: Space.m) {
                HStack(spacing: 44) {
                    MemoryGauge(page: page)
                    VStack(alignment: .leading, spacing: 10) {
                        Text(page.headline).font(Type.headline).fixedSize(horizontal: false, vertical: true).contentTransition(.opacity).accessibilityAddTraits(.isHeader)
                        HStack(spacing: Space.s) { Dot(colour: MemoryLook.colour(page)); Text(page.liveLine).font(.system(size: 14)).softText().contentTransition(.opacity) }.accessibilityElement(children: .combine)
                    }
                    .frame(maxWidth: 440, alignment: .leading)
                }
                .padding(.vertical, 22).arrives(0)
                ForEach(Array(stride(from: 0, to: tiles.count, by: isWide ? 4 : 2)), id: \.self) { from in
                    HStack(spacing: Space.m) { ForEach(tiles[from..<min(from + (isWide ? 4 : 2), tiles.count)]) { CheckCard(tile: $0) } }.fixedSize(horizontal: false, vertical: true)
                }
                .arrives(1)
                HistoryPanel(page: page, isWide: isWide).arrives(2)
                let columns = isWide ? AnyLayout(HStackLayout(alignment: .top, spacing: Space.m)) : AnyLayout(VStackLayout(spacing: Space.m))
                columns {
                    AppsPanel(memory: memory, page: page, say: say)
                    MemorySettings(memory: memory, page: page).frame(maxWidth: isWide ? 400 : .infinity)
                }
                .arrives(3)
            }
            .frame(maxWidth: 1080)
            .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
            .animation(reduced ? .easeInOut(duration: 0.2) : .smooth(duration: 0.8), value: page)
        }
    }
}

private struct Dot: View {
    let colour: Hex
    var body: some View { Circle().fill(colour.color).frame(width: 9, height: 9).shadow(color: colour.color.opacity(0.8), radius: 4).accessibilityHidden(true) }
}
/// The one-word verdict of a check: its colour and its word.
private struct Verdict: View {
    let tile: CheckTile
    var body: some View {
        HStack(spacing: 6) { Dot(colour: MemoryLook.colour(tile.tone)); Text(tile.chip).font(Type.strong).lineLimit(1).fixedSize() }
            .padding(.horizontal, 10).frame(height: 24).background(.white.opacity(0.13), in: .capsule).accessibilityElement(children: .combine)
    }
}
private struct Steps: View {
    let steps: [CheckTile.Step]
    var body: some View {
        VStack(spacing: 5) {
            ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                HStack(spacing: Space.s) {
                    Text(step.label).softText().lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Text(step.value).fontWeight(.semibold).monospacedDigit().fixedSize().contentTransition(.numericText())
                }
                .accessibilityElement(children: .combine)
            }
        }
        .font(Type.small)
    }
}

private struct CheckCard: View {
    let tile: CheckTile
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack { Text(MemoryLook.name(tile.id)).font(Type.strong).softText(); Spacer(); Verdict(tile: tile) }
            Text(tile.result).font(Type.tileTitle).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75).contentTransition(.numericText()).padding(.top, Space.m)
            Text(tile.sub).font(Type.body).softText().lineLimit(1).minimumScaleFactor(0.85).padding(.top, 2)
            Rectangle().fill(.white.opacity(0.16)).frame(height: 1).padding(.vertical, 12)
            Steps(steps: tile.steps)
            Spacer(minLength: 0)
        }
        .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity).glassPanel().accessibilityElement(children: .contain)
    }
}

private struct Panel<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) { Text(title).font(Type.tileTitle).accessibilityAddTraits(.isHeader); content }
            .padding(Space.l).frame(maxWidth: .infinity, alignment: .topLeading).glassPanel().accessibilityElement(children: .contain)
    }
}

private struct HistoryPanel: View {
    let page: MemoryPage, isWide: Bool
    @State private var showsLog = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    private let most = 60
    var body: some View {
        if let tile = page.tiles.first(where: { $0.id == .history }) {
            Panel(title: MemoryLook.name(.history)) {
                HStack(alignment: .top, spacing: Space.xl) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(tile.result).font(Type.feature); Text(tile.sub).font(Type.body).softText().padding(.top, 2)
                        Verdict(tile: tile).padding(.vertical, 12)
                        Steps(steps: tile.steps)
                        Spacer(minLength: Space.m)
                        Button(showsLog ? "Hide log" : "View log") { showsLog.toggle() }.buttonStyle(ChipButtonStyle())
                    }
                    .frame(width: isWide ? 220 : 190, alignment: .leading)
                    MemoryChart(trend: page.trend, now: page.time).frame(maxWidth: .infinity)
                }
                .frame(height: 204)
                if showsLog {
                    VStack(alignment: .leading, spacing: Space.s) {
                        Text(page.explain.count > most ? "The last \(most) entries, newest first" : "Newest first").font(Type.strong)
                        ForEach(Array(page.explain.suffix(most).reversed().enumerated()), id: \.offset) { Text($0.element).font(Type.body).softText().textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                    }
                    .transition(.opacity)
                }
            }
            .animation(Motion.slide(reduced), value: showsLog)
        }
    }
}

private struct AppsPanel: View {
    let memory: MemoryModel, page: MemoryPage
    let say: (String) -> Void
    @Environment(\.theme) private var theme
    var body: some View {
        Panel(title: "Apps by memory use") {
            if page.appRows.isEmpty { Text("No apps to show right now.").font(Type.body).softText() } else {
                Text("Memory Guard asks the app to quit. Browsers reopen their tabs next time; unsaved work in other apps may be lost.").font(Type.small).softText().fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 15) { ForEach(page.appRows) { row($0).transition(.opacity) } }
                if page.groupCount > page.groups.count { Text("The \(page.groups.count) biggest of \(page.groupCount)").font(Type.small).softText() }
            }
        }
    }
    private func row(_ app: MemoryPage.AppRow) -> some View {
        let isOver = page.overBudget.contains(app.id)
        return HStack(spacing: Space.m) {
            VStack(alignment: .leading, spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    HStack { name(app).fixedSize(); Spacer(minLength: Space.m); value(app, isOver).fixedSize() }
                    VStack(alignment: .leading, spacing: 2) { name(app).truncationMode(.middle); value(app, isOver) }
                }
                Capsule().fill(.white.opacity(0.14)).frame(height: 6).overlay {
                    GeometryReader { room in
                        Capsule().fill(isOver ? MemoryLook.colour(.attention).color : theme.accent.color).frame(width: max(6, room.size.width * app.share))
                    }
                }
                .accessibilityHidden(true)
            }
            .accessibilityElement(children: .combine)
            Group {
                if let why = app.whyNot { Text(why).font(Type.small).softText().lineLimit(3).frame(maxWidth: .infinity, alignment: .leading) }
                else if memory.quitting == app.id { HStack(spacing: Space.s) { Spinner().frame(width: 14, height: 14); Text("Asking…").font(Type.small) }.frame(height: 30) }
                else {
                    Button("Quit") { Task { if case .failed(let why) = await memory.quit(app.id) { say(why) } } }
                        .buttonStyle(ChipButtonStyle()).disabled(memory.quitting != nil).accessibilityLabel("Quit \(app.name)")
                }
            }
            .frame(width: 128, alignment: .trailing)
        }
        .frame(minHeight: 32)
    }
    private func name(_ app: MemoryPage.AppRow) -> some View { Text(app.name).font(Type.strong).lineLimit(1) }
    private func value(_ app: MemoryPage.AppRow, _ isOver: Bool) -> some View {
        HStack(spacing: 5) {
            if isOver { Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(.yellow).accessibilityLabel("Over budget") }
            Text(app.value).font(Type.body).monospacedDigit().softText().lineLimit(1).contentTransition(.numericText())
        }
    }
}

private struct MemorySettings: View {
    let memory: MemoryModel, page: MemoryPage
    @State private var queue = SaveQueue()
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        let now = memory.settings, budgets = MemoryLook.budgets(page, now), muted = page.mutedRows(now)
        Panel(title: "Settings") {
            // `TickStyle` draws what the model has, so a change that could not be saved never looks made.
            Toggle(isOn: Binding(get: { now.warnLow }, set: { on in save { .warnLow(on) } })) { Text("Warn me when memory is nearly full").font(Type.strong) }.toggleStyle(TickStyle())
            Toggle(isOn: Binding(get: { memory.opensAtLogin }, set: { memory.setOpensAtLogin($0) })) { Text("Open at login").font(Type.strong) }.toggleStyle(TickStyle())
            heading("Budgets")
            if budgets.set.isEmpty { note("No budgets. Memory Guard warns you when an app uses more than the budget you give it.") }
            ForEach(budgets.set) { row in
                line(row.name, row.line) {
                    round("minus", "\(row.lowerRemoves ? "Remove" : "Lower") the budget for \(row.name)") { step(row.id, up: false) }
                    round("plus", "Raise the budget for \(row.name)") { step(row.id, up: true) }.disabled(!row.canRaise)
                    round("xmark", "Remove the budget for \(row.name)") { save { var left = memory.settings.budgets; left[row.id] = nil; return .budgets(left) } }
                }
            }
            if !budgets.open.isEmpty {
                Menu("Add a budget") { ForEach(budgets.open) { row in Button("\(row.name) (\(row.line))") { step(row.id, up: true) } } }
                    .menuStyle(.button).buttonStyle(ChipButtonStyle()).menuIndicator(.hidden).fixedSize()
            }
            heading("Muted apps")
            if muted.isEmpty { note("No muted apps.") }
            ForEach(muted, id: \.id) { app in
                line(app.name, "No growing-app or budget warnings") {
                    Button("Unmute") { save { .unmute(app.id) } }.buttonStyle(ChipButtonStyle()).accessibilityLabel("Unmute \(app.name)")
                }
            }
        }
        .animation(Motion.slide(reduced), value: now)
    }
    /// `change` is asked for when the changes before it are saved, so it starts from what is on disk.
    private func save(_ change: @escaping @MainActor () -> SettingsChange?) {
        queue.add { if let change = change() { await memory.change(change) } }
    }
    private func step(_ id: String, up: Bool) {
        save { memory.page?.budgetRows(memory.settings).first { $0.id == id }.map { .budgets(Budget.stepped(memory.settings.budgets, $0, up: up)) } }
    }

    private func heading(_ text: String) -> some View { Text(text).font(Type.feature).padding(.top, 6).accessibilityAddTraits(.isHeader) }
    private func note(_ text: String) -> some View { Text(text).font(Type.body).softText().fixedSize(horizontal: false, vertical: true) }
    private func line(_ name: String, _ sub: String, @ViewBuilder _ buttons: () -> some View) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(Type.strong).lineLimit(1).truncationMode(.middle)
                Text(sub).font(Type.small).softText().monospacedDigit().lineLimit(2).contentTransition(.numericText())
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: Space.s)
            buttons()
        }
        .transition(.opacity)
    }
    private func round(_ symbol: String, _ label: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: symbol).font(.system(size: 11, weight: .bold)).frame(width: 12) }.buttonStyle(ChipButtonStyle()).help(label).accessibilityLabel(label)
    }
}
