import AppKit
import CareCore
import CareScanners
import SwiftUI

/// The tiles, the app manager or the updates, under the headline.
struct AppsResults: View {
    let result: CareResult, tiles: [Tile], desk: AppsDesk, model: CareModel
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        let place = desk.place(result)
        ZStack {
            switch place {
            case .tiles: Tiles(tiles: tiles, result: result, id: .apps, model: model).transition(Motion.page(reduced))
            case .uninstall: AppManager(result: result, state: model.state(.apps), desk: desk, model: model).transition(Motion.page(reduced))
            case .updates: UpdatesPane(result: result, desk: desk, model: model).transition(Motion.page(reduced))
            }
        }
        .animation(.default, value: place)
    }
}

/// A light sheet with a bar, as tall as the window allows, so that its foot stays in sight.
private struct Sheet<Tools: View, Content: View>: View {
    let title: String, back: () -> Void
    @ViewBuilder let tools: Tools
    @ViewBuilder let content: Content
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.m) {
                Button(action: back) { Label("Back", systemImage: "chevron.left").font(Type.strong).padding(Space.s).contentShape(.rect) }.buttonStyle(.plain).keyboardShortcut(.cancelAction)
                Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(1).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                tools
            }
            .padding(.horizontal, Space.m).frame(height: 54)
            Divider()
            content
        }
        .foregroundStyle(Color(red: 0.11, green: 0.1, blue: 0.19)).background(Color(red: 0.985, green: 0.982, blue: 0.993))
        .clipShape(.rect(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.3), radius: 24, y: 12)
        .environment(\.colorScheme, .light).tint(theme.glow.color)
        .frame(maxWidth: 860).containerRelativeFrame(.vertical) { height, _ in max(380, height - 150) }
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }
}

// MARK: Uninstalling

struct AppManager: View {
    let result: CareResult, state: SectionState, desk: AppsDesk, model: CareModel
    @State private var query = ""
    @State private var sort = AppSort.size
    @State private var open: Set<ItemID>
    @State private var chosen: [ItemID]?
    @FocusState private var isSearching: Bool
    @FocusState private var isOnList: Bool
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduced

    init(result: CareResult, state: SectionState, desk: AppsDesk, model: CareModel) {
        self.result = result; self.state = state; self.desk = desk; self.model = model
        // What is ticked is in sight, also after a visit to another page.
        _open = State(initialValue: Set(AppsRules.entries(result).filter { $0.all.contains { state.ticked.contains($0.id) } }.map(\.id)))
    }

    var body: some View {
        let lines = AppsRules.lines(AppsRules.shown(AppsRules.entries(result), query: query, sort: sort), open: open)
        Sheet(title: "Uninstall apps", back: { desk.open(.tiles, result) }) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search apps", text: $query).textFieldStyle(.plain).focused($isSearching)
            }
            .font(Type.body).padding(.horizontal, 10).frame(width: 180, height: 30).background(.black.opacity(0.055), in: .capsule)
            .background { Button("") { isSearching = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true) }
            Picker("Sort by", selection: $sort) { ForEach(AppSort.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.menu).fixedSize().font(Type.body)
        } content: {
            Text("Ticking an app also ticks its settings and data. Untick anything you want to keep. Everything goes to the Trash.")
                .font(.system(size: 12)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Space.l).padding(.vertical, 10)
            if lines.isEmpty {
                Text(query.trimmingCharacters(in: .whitespaces).isEmpty ? "Nothing here." : "Nothing matches.").font(Type.body).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else { list(lines) }
            Divider()
            foot
        }
    }

    private func list(_ lines: [AppLine]) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(lines) { line in
                        AppRow(line: line, isOn: state.ticked.contains(line.item.id), isOpen: open.contains(line.entry.id), tick: { tick(line, $0) }, toggle: { toggle(line.entry.id) })
                            .padding(.horizontal, 10)
                            .background(line.id == chosen ? theme.glow.color.opacity(isOnList ? 0.16 : 0.08) : .clear, in: .rect(cornerRadius: 9, style: .continuous))
                            .contentShape(.rect).onTapGesture { chosen = line.id; isOnList = true }
                            .accessibilityElement(children: .contain).accessibilityAddTraits(line.id == chosen ? .isSelected : [])
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, 10).padding(.bottom, 10)
            }
            .focusable().focusEffectDisabled().focused($isOnList)
            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                guard let next = Look.next(lines.map(\.id), after: chosen, by: press.key == .upArrow ? -1 : 1) else { return .ignored }
                chosen = next; scroll.scrollTo(next)
                return .handled
            }
            .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in // shows and hides the data, as in an outline
                guard let line = lines.first(where: { $0.id == chosen }), !line.entry.data.isEmpty, open.contains(line.entry.id) == (press.key == .leftArrow) else { return .ignored }
                toggle(line.entry.id); chosen = [line.entry.id, line.entry.id]
                return .handled
            }
            .onKeyPress(.space) {
                guard let line = lines.first(where: { $0.id == chosen }), Rules.isTickable(line.item) else { return .ignored }
                tick(line, !state.ticked.contains(line.item.id))
                return .handled
            }
        }
    }
    private func tick(_ line: AppLine, _ on: Bool) {
        state.ticked = AppsRules.tick(line, on, state.ticked)
        if line.isApp, on, !line.entry.data.isEmpty { withAnimation(Motion.slide(reduced)) { _ = open.insert(line.entry.id) } }
    }
    private func toggle(_ id: ItemID) { withAnimation(Motion.slide(reduced)) { if open.remove(id) == nil { open.insert(id) } } }

    private var foot: some View {
        let picked = AppsRules.picked(result, state.ticked), apps = picked.filter { $0.kind == .app }.map(\.name)
        return HStack(spacing: Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(AppsRules.total(picked)).font(Type.strong).monospacedDigit().contentTransition(.numericText()).animation(.easeOut(duration: 0.25), value: picked.count)
                if !apps.isEmpty { Text(apps.joined(separator: ", ")).font(Type.small).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer()
            if state.isRemoving { Spinner(color: theme.glow.cg()).frame(width: 16, height: 16) }
            Button(state.isRemoving ? "Removing…" : "Uninstall") { Task { await model.remove(picked.map(\.id), in: .apps) } }
                .buttonStyle(FilledButtonStyle()).disabled(picked.isEmpty || state.isRemoving)
        }
        .padding(.horizontal, Space.l).frame(height: 60)
    }
}

private struct AppRow: View {
    let line: AppLine, isOn: Bool, isOpen: Bool, tick: (Bool) -> Void, toggle: () -> Void
    @Environment(\.theme) private var theme
    var body: some View {
        let item = line.item, note = AppsRules.note(line), count = line.entry.data.count
        HStack(spacing: 12) {
            Toggle("Select \(item.name)", isOn: Binding(get: { isOn }, set: { tick($0) }))
                .toggleStyle(TickStyle(onLight: true)).labelStyle(.titleOnly).frame(width: 19, alignment: .leading).clipped().disabled(!Rules.isTickable(item))
            if line.isApp { AppIcon(path: item.path).frame(width: 34, height: 34).accessibilityHidden(true) }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Space.s) {
                    Text(item.name).fontWeight(line.isApp ? .semibold : .medium).foregroundStyle(Rules.isTickable(item) ? .primary : .secondary).truncationMode(.middle)
                    if line.isApp, line.entry.info?.isRunning == true {
                        Text("Open").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Color(red: 0.05, green: 0.4, blue: 0.2)).fixedSize()
                            .padding(.horizontal, 7).padding(.vertical, 2).background(.green.opacity(0.18), in: .capsule)
                    }
                }
                if !note.isEmpty { Text(note).font(Type.small).foregroundStyle(.secondary).help(note) }
            }
            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            if line.isApp, count > 0 {
                Button(action: toggle) {
                    HStack(spacing: 5) {
                        Text(Rules.plural(count, "data item"))
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(isOpen ? 90 : 0))
                    }
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(theme.base.color).padding(.horizontal, 10).frame(height: 26)
                    .background(theme.glow.color.opacity(0.1), in: .capsule).contentShape(.capsule)
                }
                .buttonStyle(.plain).fixedSize().accessibilityLabel("\(Rules.plural(count, "data item")) of \(item.name)").accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            }
            let bytes = line.isApp ? line.entry.bytes : item.bytes
            Text(bytes > 0 ? ByteText.short(bytes) : "–").fontWeight(line.isApp ? .semibold : .regular).monospacedDigit().frame(width: 68, alignment: .trailing)
        }
        .font(Type.body).padding(.leading, line.isApp ? 0 : 65).frame(height: line.isApp ? 54 : 42)
    }
}

/// An app's own icon, read when its row comes into sight.
private struct AppIcon: View {
    let path: String?
    @State private var image: CGImage?
    var body: some View {
        ZStack { if let image { Image(decorative: image, scale: 2).resizable().scaledToFit() } else { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.black.opacity(0.06)).padding(2) } }
            .task(id: path) { if let path { image = await AppIcons.shared.icon(path) } }
    }
}
/// Reads icons one at a time, away from the main thread, and keeps them.
private actor AppIcons {
    static let shared = AppIcons()
    private var made: [String: CGImage] = [:]
    func icon(_ path: String) -> CGImage? {
        if let old = made[path] { return old }
        var box = CGRect(x: 0, y: 0, width: 68, height: 68)
        let new = NSWorkspace.shared.icon(forFile: path).cgImage(forProposedRect: &box, context: nil, hints: nil)
        made[path] = new
        return new
    }
}

// MARK: Updates

struct UpdatesPane: View {
    let result: CareResult, desk: AppsDesk, model: CareModel
    @Environment(\.theme) private var theme
    var body: some View {
        Sheet(title: "Updates", back: { desk.open(.tiles, result) }) {
            if !desk.isChecking { Button("Check again") { Task { await desk.check(result, model) } }.buttonStyle(FilledButtonStyle()) }
        } content: {
            Text("Memory Guard only looks. It never downloads or installs an update; you update from the app, the App Store or Homebrew.")
                .font(.system(size: 12)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Space.l).padding(.vertical, 10)
            if let report = desk.report(result), !desk.isChecking {
                if report.updates.isEmpty { Text(AppsRules.noUpdates(report)).font(Type.body).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity) } else {
                    ScrollView { LazyVStack(spacing: 0) { ForEach(Array(report.updates.enumerated()), id: \.offset) { row($0.element) } }.padding(.horizontal, Space.l) }
                }
                if report.unchecked > 0 {
                    Divider()
                    Text("\(Rules.plural(report.unchecked, "app")) could not be checked. They may have updates; look inside each app.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Space.l).padding(.vertical, Space.m)
                }
            } else {
                HStack(spacing: 10) { Spinner(color: theme.glow.cg()).frame(width: 18, height: 18); Text("Checking for newer versions…") }
                    .font(Type.body).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityElement(children: .combine)
            }
        }
    }
    private func row(_ update: AppUpdate) -> some View {
        let button = AppsRules.button(update.source)
        return HStack(spacing: Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(update.name).fontWeight(.semibold).truncationMode(.middle)
                Text("\(update.from) → \(update.to)").font(.system(size: 12)).monospacedDigit().accessibilityLabel("From \(update.from) to \(update.to)")
                Text(button.does).font(Type.small).foregroundStyle(.secondary)
            }
            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Button(button.title) { act(update) }.buttonStyle(FilledButtonStyle()).fixedSize().accessibilityLabel("\(button.title): \(update.name)").accessibilityHint(button.does)
        }
        .font(Type.body).frame(height: 66)
    }
    private func act(_ update: AppUpdate) {
        switch update.source {
        case .app: Task { if case .done = await model.act(.apps, "openApp", update.appID) { model.say("Look for the update option inside \(update.name).") } }
        case .store: Task { await model.act(.apps, "openStore") }
        case .homebrew(let command):
            NSPasteboard.general.clearContents()
            model.say(NSPasteboard.general.setString(command, forType: .string) ? "Copied. Paste it into Terminal to update." : "Run this in Terminal: \(command)")
        }
    }
}
