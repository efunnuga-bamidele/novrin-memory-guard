import AppKit
import CareCore
import SwiftUI

/// The review manager: areas on the left, filters next to them, the files on the right. A light sheet of paper over the section.
struct ReviewPage: View {
    let model: CareModel
    @Bindable var manager: ReviewManager
    @State private var picked: ItemID?
    @State private var isNarrow = false
    @FocusState private var isSearching: Bool
    @FocusState private var isOnList: Bool
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var state: SectionState { model.state(manager.section) }
    private let line = Color.black.opacity(0.09)

    var body: some View {
        VStack(spacing: 0) {
            header.frame(height: 54)
            line.frame(height: 1)
            HStack(spacing: 0) {
                areas.frame(width: 196)
                line.frame(width: 1)
                filters.frame(width: 212)
                line.frame(width: 1)
                files.frame(maxWidth: .infinity, maxHeight: .infinity).onGeometryChange(for: Bool.self) { $0.size.width < 520 } action: { isNarrow = $0 }
            }
            line.frame(height: 1)
            footer.frame(height: 60)
        }
        .foregroundStyle(Color(red: 0.11, green: 0.1, blue: 0.19))
        .background(Color(red: 0.985, green: 0.982, blue: 0.993))
        .clipShape(.rect(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.7)) }
        .shadow(color: .black.opacity(0.35), radius: 30, y: 14)
        .environment(\.colorScheme, .light).tint(theme.glow.color)
        .accessibilityElement(children: .contain).accessibilityLabel("Review")
    }

    private var header: some View {
        ZStack {
            Text(model.pages[manager.section]!.title).font(.system(size: 14, weight: .semibold)).accessibilityAddTraits(.isHeader)
            HStack(spacing: Space.m) {
                Button { model.closeManager() } label: { Label("Back", systemImage: "chevron.left").font(Type.strong).padding(Space.s).contentShape(.rect) }.buttonStyle(.plain).keyboardShortcut(.cancelAction)
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Search", text: $manager.query).textFieldStyle(.plain).focused($isSearching)
                }
                .font(Type.body).padding(.horizontal, 10).frame(width: 190, height: 30).background(.black.opacity(0.055), in: .capsule)
                .background { Button("") { isSearching = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true) }
                Picker("Sort by", selection: $manager.sort) { ForEach(SortOrder.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.menu).fixedSize().font(Type.body)
            }
        }
        .padding(.horizontal, Space.m)
    }

    private func row(_ title: String, _ value: String, _ isOn: Bool, isUnread: Bool = false, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack(spacing: Space.s) {
                Text(title).fontWeight(isOn ? .semibold : .medium).lineLimit(2).multilineTextAlignment(.leading)
                if isUnread { Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(.orange).accessibilityLabel("Not fully checked") }
                Spacer(minLength: 4)
                Text(value).foregroundStyle(.secondary).monospacedDigit().fixedSize()
            }
            .font(Type.body).padding(.horizontal, 10).padding(.vertical, Space.s)
            .background(isOn ? theme.glow.color.opacity(0.16) : .clear, in: .rect(cornerRadius: 9, style: .continuous)).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
    }
    private var areas: some View {
        ScrollView { VStack(spacing: 2) {
            ForEach(state.result.map { model.reviewed(manager.section, $0) } ?? []) { group in
                row(group.title, group.isUnread && group.items.isEmpty ? "–" : Rules.size(group.items), group.id == manager.group, isUnread: group.isUnread) { manager.open(group.id) }
            }
        }.padding(12).animation(Motion.slide(reduced), value: manager.group) }
    }
    private var filters: some View {
        let items = manager.current?.items ?? []
        return ScrollView { VStack(alignment: .leading, spacing: 2) {
            Text(manager.current?.title ?? "").font(.system(size: 16, weight: .semibold)).padding(.horizontal, 10).padding(.top, 6)
            if let note = manager.current?.note, !note.isEmpty { Text(note).font(.system(size: 12)).lineSpacing(2).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.top, 4) }
            Spacer().frame(height: Space.s)
            row("All", Rules.size(items), manager.kind == nil && !manager.onlyTicked) { manager.filter() }
            row("Selected", Rules.size(items.filter { state.ticked.contains($0.id) }), manager.onlyTicked) { manager.filter(onlyTicked: true) }
            ForEach(Rules.kinds(items), id: \.self) { kind in row(kind.rawValue, Rules.size(items.filter { $0.kind == kind }), manager.kind == kind) { manager.filter(kind: kind) } }
        }.padding(12) }
    }

    @ViewBuilder private var files: some View {
        let rows = manager.rows, can = rows.contains(where: Rules.isTickable)
        VStack(spacing: 0) {
            if can {
                Toggle(isOn: Binding(get: { manager.allTicked }, set: { manager.tickAll($0) })) { Text(rows.contains { $0.set != nil && Rules.isTickable($0) } ? "Select all but one copy of each" : "Select all").font(Type.strong) }
                    .toggleStyle(TickStyle(onLight: true)).disabled(state.isRemoving).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).frame(height: 42)
            }
            if rows.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: manager.current?.isUnread == true ? "lock" : manager.query.isEmpty ? "tray" : "magnifyingglass").font(.system(size: 30, weight: .light))
                    Text(Look.emptyList(manager.current, query: manager.query)).font(Type.body)
                }
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list(Array(rows.prefix(manager.shown)), more: rows.count - manager.shown)
            }
        }
    }

    /// Not a `List`: next to a text field, its table and the window ask each other for layout until AppKit gives up and quits the app.
    private func list(_ rows: [CareItem], more: Int) -> some View {
        let last = manager.lastCopies
        return ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { item in
                        VStack(spacing: 0) {
                            if let heading = manager.headings[item.id] { setHeading(heading, isFirst: item.id == rows.first?.id) }
                            FileRow(item: item, state: state, theme: theme, why: item.blocked ?? (last.contains(item.id) ? Rules.whyLast(item) : nil), hasPreview: manager.section == .clutter,
                                    // Beside a preview in a small window, the name and the reason need the room more than the date does.
                                    hasDate: manager.section != .clutter || !isNarrow || (manager.sort == .date && !last.contains(item.id))) { manager.tick(item, $0) }
                                .padding(.horizontal, 10)
                                .background(item.id == picked ? theme.glow.color.opacity(isOnList ? 0.16 : 0.08) : .clear, in: .rect(cornerRadius: 9, style: .continuous))
                                .contentShape(.rect).onTapGesture { picked = item.id; isOnList = true }
                                .accessibilityElement(children: .contain).accessibilityAddTraits(item.id == picked ? .isSelected : [])
                        }
                    }
                    if more > 0 { Button("Show more (\(more.formatted()) left)") { manager.showMore() }.padding(Space.m) }
                }
                .padding(.horizontal, 10).padding(.bottom, 10)
            }
            .disabled(state.isRemoving)
            .focusable().focusEffectDisabled().focused($isOnList)
            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in // the arrows choose a row, Space ticks it
                guard let next = Look.next(rows.map(\.id), after: picked, by: press.key == .upArrow ? -1 : 1) else { return .ignored }
                picked = next
                scroll.scrollTo(next)
                return .handled
            }
            .onKeyPress(.space) {
                guard let picked, let item = rows.first(where: { $0.id == picked }) else { return .ignored }
                return manager.tick(item, !state.ticked.contains(picked)) ? .handled : .ignored
            }
        }
    }
    private func setHeading(_ text: String, isFirst: Bool) -> some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(theme.base.color).accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).frame(height: 30, alignment: .bottom).padding(.bottom, 4)
            .overlay(alignment: .top) { if !isFirst { line.frame(height: 1).padding(.horizontal, 10) } }.padding(.top, isFirst ? 0 : 6)
    }

    private var footer: some View {
        let items = state.result?.items().filter { state.ticked.contains($0.id) } ?? [], files = Rules.once(items)
        let path = manager.rows.first { $0.id == picked }?.path
        return HStack(spacing: Space.l) {
            VStack(alignment: .leading, spacing: 2) {
                Text(files.isEmpty ? "No items selected" : "\(Rules.plural(files.count, "item")) selected · \(Rules.size(files))").font(Type.strong).monospacedDigit().contentTransition(.numericText())
                    .animation(.easeOut(duration: 0.25), value: files.count)
                if let path { Text(path).font(Type.small).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled) }
            }
            Spacer()
            if state.isRemoving { Spinner(color: theme.glow.cg()).frame(width: 16, height: 16) }
            Button(state.isRemoving ? "Removing…" : "Remove") { let ids = items.map(\.id); Task { await model.remove(ids, in: manager.section) } }
                .buttonStyle(FilledButtonStyle()).disabled(items.isEmpty || state.isRemoving)
        }
        .padding(.horizontal, Space.l)
    }
}

private struct FileRow: View {
    let item: CareItem, state: SectionState, theme: Theme
    /// Why it cannot be ticked now; empty when there is nothing to say about it.
    let why: String?
    let hasPreview: Bool, hasDate: Bool, tick: (Bool) -> Void
    @State private var isOver = false
    @Environment(\.shellActions) private var actions
    var body: some View {
        let blocked = item.blocked != nil, reason = why.flatMap { $0.isEmpty ? nil : $0 }
        HStack(spacing: 12) {
            Toggle("Select \(item.name)", isOn: Binding(get: { state.ticked.contains(item.id) }, set: { tick($0) }))
                .toggleStyle(TickStyle(onLight: true)).labelStyle(.titleOnly).frame(width: 19, alignment: .leading).clipped().disabled(why != nil).accessibilityHint(reason ?? "")
            if hasPreview { FilePreview(item: item) }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).fontWeight(.semibold).foregroundStyle(blocked ? .secondary : .primary)
                Text(reason ?? item.detail ?? Rules.place(item.path)).font(Type.small).foregroundStyle(.secondary)
            }
            .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
            if let path = item.path {
                Button { actions.reveal(path) } label: { Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .semibold)).frame(width: 24, height: 24).contentShape(.rect) }
                    .buttonStyle(.plain).foregroundStyle(theme.glow.color).opacity(isOver ? 1 : 0.35).help("Show in Finder").accessibilityLabel("Show \(item.name) in Finder")
            }
            if hasDate, let date = item.date { Text(date.formatted(.dateTime.day().month(.abbreviated).year())).foregroundStyle(.secondary) }
            Text(item.bytes > 0 ? ByteText.short(item.bytes) : "–").fontWeight(.semibold).monospacedDigit().frame(width: 68, alignment: .trailing)
        }
        .font(Type.body).frame(height: 46).onHover { isOver = $0 }
        .contextMenu {
            if let path = item.path {
                Button("Show in Finder") { actions.reveal(path) }
                Button("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(path, forType: .string) }
            }
        }
    }
}
