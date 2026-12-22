import CareCore
import CareScanners
import SwiftUI

/// Where the person was in the map, so that coming back to the section returns there. A new scan starts at the top.
@MainActor final class LensPlace {
    var trail: [LensNode] = []
    private var time: Date?
    private var index = LensIndex([]), count = -1

    func trail(_ tree: LensNode, _ result: CareResult) -> [LensNode] {
        if time != result.time || trail.isEmpty { time = result.time; trail = [tree]; count = -1 }
        return trail
    }
    /// The items change without a new scan when another section removes some of them.
    func index(_ result: CareResult) -> LensIndex {
        let now = result.groups.reduce(0) { $0 + $1.items.count }
        if now != count { count = now; index = LensIndex(result.items()) }
        return index
    }
}

/// The open folder as bubbles drawn to size, beside a list of the same things.
struct LensView: View {
    /// One folder's bubbles. While the map zooms there are two: the one left and the one gone to.
    private struct Floor: Identifiable {
        let id = UUID()
        let entries: [LensEntry]
        var circles: [Lens.Circle]
        var from = Lens.Pose.rest, leaving: Lens.Pose?
        /// The bubbles come up one after the other, after this many seconds.
        var pops: Double?
    }
    private let index: LensIndex, place: LensPlace, state: SectionState, model: CareModel, isUnchecked: Bool
    @State private var trail: [LensNode]
    @State private var entries: [LensEntry]
    @State private var floors: [Floor] = []
    @State private var size = CGSize.zero
    @State private var over: String?
    @State private var picked: String?
    @State private var shown: String?
    @FocusState private var isFocused: Bool
    @Environment(\.shellActions) private var actions
    @Environment(\.accessibilityReduceMotion) private var reduced

    init(tree: LensNode, result: CareResult, place: LensPlace, model: CareModel) {
        let trail = place.trail(tree, result), index = place.index(result)
        self.index = index; self.place = place; self.model = model; state = model.state(.lens); isUnchecked = Look.unchecked(result) != nil
        _trail = State(initialValue: trail); _entries = State(initialValue: Lens.entries(of: trail.last!, index))
    }
    private var here: LensNode { trail.last! }
    private var hot: String? { over ?? picked }

    var body: some View {
        let paths = Lens.paths(state.ticked, index), marks = entries.map { Lens.mark($0, state.ticked, paths) }
        VStack(spacing: 10) {
            pathBar.frame(height: 30)
            GeometryReader { room in
                HStack(spacing: Space.m) {
                    list(marks).frame(width: min(380, max(270, room.size.width * 0.34)))
                    map(marks)
                }
            }
            .focusable().focusEffectDisabled().focused($isFocused)
            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                over = nil; picked = Look.next(entries.map(\.id), after: picked, by: press.key == .upArrow ? -1 : 1); shown = picked
                return .handled
            }
            .onKeyPress(keys: [.return, .rightArrow, .leftArrow, .space]) { press in key(press.key) ? .handled : .ignored }
            foot.frame(height: 34)
        }
        // What is left of the page under the headline and over the notice.
        .containerRelativeFrame(.vertical) { height, _ in max(340, height - (isUnchecked ? 200 : 128)) }
        .onAppear { isFocused = true }
        .onDisappear { place.trail = trail }
    }

    // MARK: The way here

    private var pathBar: some View {
        HStack(spacing: 2) {
            Button { up(to: trail.count - 2) } label: { Label("Back", systemImage: "chevron.left").font(Type.strong).padding(.horizontal, Space.s).frame(height: 30).contentShape(.rect) }
                .buttonStyle(.plain).keyboardShortcut(.cancelAction).disabled(trail.count < 2).opacity(trail.count < 2 ? 0.7 : 1).padding(.trailing, Space.s)
            ForEach(Array(trail.enumerated()), id: \.element.id) { n, folder in
                let isLast = n == trail.count - 1
                if n > 0 { Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).opacity(0.5).accessibilityHidden(true) }
                Button { up(to: n) } label: { Text(folder.name).font(isLast ? Type.strong : Type.body).lineLimit(1).truncationMode(.middle).padding(.horizontal, 7).frame(height: 30).contentShape(.rect) }
                    .buttonStyle(.plain).opacity(isLast ? 1 : 0.8).allowsHitTesting(!isLast).layoutPriority(isLast ? 1 : 0).help(folder.name)
                    .accessibilityAddTraits(isLast ? .isSelected : []).transition(.opacity)
            }
            Spacer(minLength: Space.m)
            Text(here.isUnread ? "Not read" : ByteText.short(here.bytes) + (here.isPartial ? "+" : "")).font(Type.strong).monospacedDigit().fixedSize().contentTransition(.numericText())
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Folder path")
    }

    // MARK: The list

    private func list(_ marks: [Lens.Mark]) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { n, entry in
                        LensRow(entry: entry, part: here.bytes > 0 ? Double(entry.bytes) / Double(here.bytes) : 0, mark: marks[n], isHot: hot == entry.id,
                                act: act(entry), tick: { choose(entry, $0) }, reveal: entry.item?.path.map { path in { actions.reveal(path) } })
                            .onHover { hover(entry, $0) }
                    }
                    if let note = Lens.note(here) { Text(note).font(Type.small).softText().fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding(10) }
                }
                .padding(6)
            }
            .id(here.path).transition(.opacity)
            .onChange(of: shown) { _, id in if let id { withAnimation(Motion.slide(reduced)) { scroll.scrollTo(id) } } }
        }
        .clipShape(.rect(cornerRadius: 16, style: .continuous)).glassPanel(radius: 16)
    }

    // MARK: The map

    private func map(_ marks: [Lens.Mark]) -> some View {
        ZStack {
            ForEach(floors) { floor in
                let isHere = floor.id == floors.last?.id
                Standing(from: floor.from, leaving: floor.leaving) {
                    ZStack {
                        ForEach(Array(floor.entries.enumerated()), id: \.element.id) { n, entry in
                            LensBubble(entry: entry, number: n, radius: floor.circles[n].r, isTicked: isHere && marks.indices.contains(n) && marks[n].isOn, isHot: isHere && hot == entry.id,
                                       delay: floor.pops.map { $0 + Double(n) * 0.016 }, act: act(entry))
                                .onHover { hover(entry, $0); if $0 { shown = entry.id } }
                                .position(x: floor.circles[n].x, y: floor.circles[n].y).zIndex(isHere && hot == entry.id ? 1 : 0)
                        }
                    }
                }
                .allowsHitTesting(isHere).accessibilityHidden(!isHere).transition(.identity)
            }
            if entries.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: here.isUnread || here.isPartial ? "lock" : "tray").font(.system(size: 34, weight: .light))
                    Text(Lens.note(here) ?? "").font(Type.body).multilineTextAlignment(.center)
                }
                .softText().padding(Space.l)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            let entry = entries.first { $0.id == hot }
            Text(entry.map { "\($0.name) · \($0.size)" } ?? " ").font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle).padding(.horizontal, 12).frame(height: 26)
                .background(Color(red: 0.07, green: 0.04, blue: 0.17).opacity(0.88), in: .capsule).opacity(entry == nil ? 0 : 1).animation(.easeOut(duration: 0.15), value: entry == nil)
                .padding(.horizontal, Space.l).allowsHitTesting(false).accessibilityHidden(true)
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { new in
            guard new.width > 0, new.height > 0 else { return }
            size = new
            var floor = floors.last ?? Floor(entries: entries, circles: [], pops: reduced ? nil : 0.2)
            floor.circles = circles(); floors = [floor]
        }
        .padding(10) // room for the shadows
        .contentShape(.rect).clipShape(.rect(cornerRadius: 16, style: .continuous))
    }
    /// Only the open folder is ever laid out.
    private func circles() -> [Lens.Circle] { Lens.layout(entries.map(\.bytes), in: size) }

    // MARK: Going in and out

    private func act(_ entry: LensEntry) -> (() -> Void)? {
        if entry.canOpen { return { enter(entry) } }
        guard let item = entry.item else { return nil }
        return {
            if let why = item.blocked { model.say(why.isEmpty ? entry.name : "\(entry.name): \(why)") } else { choose(entry, !state.ticked.contains(item.id)) }
        }
    }
    private func enter(_ entry: LensEntry) {
        guard let node = entry.node, let spot = spot(of: entry.id) else { return }
        go(to: trail + [node], leaving: .near(spot, in: size), from: { .rest }, pops: true)
    }
    private func up(to n: Int) {
        guard n >= 0, n < trail.count - 1 else { return }
        let left = trail[n + 1].path
        go(to: Array(trail.prefix(n + 1)), leaving: nil, from: { spot(of: left).map { .near($0, in: size) } ?? .faded }, pops: false)
        picked = left; shown = left
    }
    private func spot(of id: String) -> Lens.Circle? {
        guard let floor = floors.last, let n = floor.entries.firstIndex(where: { $0.id == id }) else { return nil }
        return floor.circles[n]
    }
    /// `leaving`: how the old bubbles go; nil when they shrink into the bubble of the folder come out of.
    private func go(to new: [LensNode], leaving: Lens.Pose?, from: () -> Lens.Pose, pops: Bool) {
        let left = trail.last!.path
        over = nil; picked = nil; shown = nil
        withAnimation(.easeOut(duration: 0.2)) { trail = new; entries = Lens.entries(of: new.last!, index) }
        place.trail = new
        guard var old = floors.last else { return }
        var next = Floor(entries: entries, circles: circles(), pops: pops && !reduced ? 0.14 : nil)
        let back = next.entries.firstIndex { $0.id == left }.map { next.circles[$0] }
        old.leaving = reduced ? .faded : leaving ?? back.map { .far($0, in: size) } ?? .faded
        next.from = reduced ? .faded : pops ? .rest : back.map { .near($0, in: size) } ?? .faded
        withAnimation(reduced ? .easeInOut(duration: 0.2) : .timingCurve(0.45, 0.05, 0.25, 1, duration: 0.5)) { floors = [old, next] } completion: { floors.removeAll { $0.id == old.id } }
    }
    private func key(_ key: KeyEquivalent) -> Bool {
        if key == .leftArrow { up(to: trail.count - 2); return true }
        guard let entry = entries.first(where: { $0.id == hot }) else { return false }
        switch key {
        case .rightArrow: if entry.canOpen { enter(entry) }
        case .space: if let item = entry.item, !Lens.mark(entry, state.ticked, Lens.paths(state.ticked, index)).isFixed { choose(entry, !state.ticked.contains(item.id)) }
        default: act(entry)?()
        }
        return true
    }
    private func hover(_ entry: LensEntry, _ isOver: Bool) {
        if isOver { over = entry.id } else if over == entry.id { over = nil }
    }

    // MARK: Ticks

    private func choose(_ entry: LensEntry, _ on: Bool) { if let item = entry.item { state.ticked = Lens.tick(state.ticked, item.id, on: on, index) } }

    private var foot: some View {
        let ids = Lens.topmost(state.ticked, index), chosen = ids.compactMap { index.byID[$0] }
        return HStack(spacing: Space.m) {
            Text(chosen.isEmpty ? "Nothing selected" : "\(Rules.plural(chosen.count, "item")) selected · \(Rules.size(chosen))").font(Type.strong).monospacedDigit()
                .contentTransition(.numericText()).animation(.easeOut(duration: 0.25), value: chosen.count).accessibilityAddTraits(.updatesFrequently)
            Spacer()
            if !chosen.isEmpty { Button("Clear") { state.ticked = [] }.buttonStyle(ChipButtonStyle()) }
            Button(state.isRemoving ? "Removing…" : "Remove") { Task { await model.remove(Array(ids), in: .lens) } }.buttonStyle(FilledButtonStyle()).disabled(chosen.isEmpty)
        }
    }
}

/// Moves a folder's bubbles from one pose to the next.
private struct Standing<Content: View>: View {
    let from: Lens.Pose, leaving: Lens.Pose?
    @ViewBuilder let content: Content
    @State private var isHere = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        let pose = leaving ?? (isHere ? .rest : from)
        content.scaleEffect(pose.scale).offset(x: pose.x, y: pose.y).opacity(pose.opacity)
            .onAppear { withAnimation(reduced ? .easeInOut(duration: 0.2) : .timingCurve(0.45, 0.05, 0.25, 1, duration: 0.5)) { isHere = true } }
    }
}

extension LensEntry {
    var symbol: String {
        switch kind {
        case .folder: "folder.fill"
        case .file: "doc.fill"
        case .hidden: "eye.slash.fill"
        case .smaller: "circle.grid.3x3.fill"
        case .unread: "lock.fill"
        }
    }
    /// The light and the dark of its glass. Folders next to each other differ a little.
    func tint(_ number: Int) -> (Hex, Hex) {
        switch kind {
        case .folder: [(0x9A6BFF, 0x4A1FC0), (0xB565F0, 0x5E1C9E), (0x7F7BFF, 0x3230B8), (0xCB62D6, 0x702090), (0x8A5CF5, 0x3A1A9E)][number % 5]
        case .file: (0x45A6E0, 0x1B4FA6)
        case .hidden: (0x8088AC, 0x383D66)
        case .smaller, .unread: (0xFFFFFF, 0xFFFFFF)
        }
    }
}

private struct LensBubble: View {
    let entry: LensEntry, number: Int, radius: Double, isTicked: Bool, isHot: Bool, delay: Double?, act: (() -> Void)?
    @State private var isHere = false
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        let isUp = isHere || delay == nil
        Button { act?() } label: {
            ZStack {
                glass
                VStack(spacing: 2) {
                    if radius >= 54 { Image(systemName: entry.symbol).font(.system(size: radius / 4.6)).opacity(0.9).padding(.bottom, 2) }
                    if radius >= 26 { Text(entry.name).fontWeight(.semibold).truncationMode(.middle) } else if radius >= 11 { Image(systemName: entry.symbol).font(.system(size: radius * 0.7)).opacity(0.9) }
                    if radius >= 36 { Text(entry.size).font(.system(size: font * 0.86)).monospacedDigit().opacity(0.9) }
                }
                .font(.system(size: font)).lineLimit(1).shadow(color: theme.deep.color.opacity(0.7), radius: 3, y: 1).frame(width: radius * 1.6)
            }
            .overlay(alignment: .topTrailing) {
                if isTicked, radius >= 16 {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(theme.base.color).frame(width: 20, height: 20).background(.white, in: .circle)
                        .shadow(color: theme.deep.color.opacity(0.5), radius: 3, y: 1).padding(radius * 0.29 - 10 < 0 ? 0 : radius * 0.29 - 10).transition(.scale)
                }
            }
            .frame(width: radius * 2, height: radius * 2).contentShape(.circle)
        }
        .buttonStyle(Press(isOff: act == nil))
        .scaleEffect(!isUp ? 0.01 : isHot && !reduced ? 1.045 : 1).offset(y: isUp ? 0 : 26).opacity(isUp ? 1 : 0).brightness(isHot ? 0.1 : 0)
        .animation(Motion.press(reduced), value: isHot).animation(Motion.press(reduced), value: isTicked)
        .onAppear { if let delay { withAnimation(.spring(response: 0.5, dampingFraction: 0.66).delay(delay)) { isHere = true } } }
        .accessibilityLabel(entry.spoken).accessibilityHint(entry.canOpen ? "Opens it" : "").accessibilityAddTraits(isTicked ? .isSelected : [])
    }
    private var font: Double { max(11, min(19, radius / 5)) }

    @ViewBuilder private var glass: some View {
        let (light, dark) = entry.tint(number), rim = isTicked ? 3.0 : 1.0
        switch entry.kind {
        case .unread: Circle().fill(.white.opacity(0.05)); Circle().strokeBorder(.white.opacity(0.75), style: StrokeStyle(lineWidth: 1.5, dash: radius < 20 ? [2.5, 2] : [5, 4]))
        case .smaller: Circle().fill(.white.opacity(0.1)); Circle().strokeBorder(.white.opacity(0.35))
        case .folder, .file, .hidden:
            Circle().fill(LinearGradient(colors: [light.color, dark.color], startPoint: .topLeading, endPoint: .bottomTrailing)).shadow(color: theme.deep.color.opacity(0.45), radius: min(12, radius * 0.25), y: min(8, radius * 0.15))
            Circle().fill(RadialGradient(colors: [light.color.opacity(0.9), light.color.opacity(0)], center: UnitPoint(x: 0.5, y: 1.1), startRadius: 0, endRadius: radius * 1.1))
            Circle().fill(RadialGradient(colors: [.white.opacity(0.55), .white.opacity(0)], center: UnitPoint(x: 0.3, y: 0.16), startRadius: 0, endRadius: radius * 0.75))
            Circle().strokeBorder(LinearGradient(colors: [.white.opacity(isTicked ? 1 : 0.85), .white.opacity(isTicked ? 1 : 0.12)], startPoint: .top, endPoint: .bottom), lineWidth: rim)
        }
    }
    private struct Press: ButtonStyle {
        let isOff: Bool
        @Environment(\.accessibilityReduceMotion) private var reduced
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.scaleEffect(configuration.isPressed && !isOff && !reduced ? 0.96 : 1).animation(Motion.press(reduced), value: configuration.isPressed)
        }
    }
}

private struct LensRow: View {
    let entry: LensEntry, part: Double, mark: Lens.Mark, isHot: Bool, act: (() -> Void)?, tick: @MainActor @Sendable (Bool) -> Void, reveal: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        let (light, dark) = entry.tint(0), isPlain = entry.kind == .smaller || entry.kind == .unread
        HStack(spacing: 10) {
            Toggle("Select \(entry.name)", isOn: Binding(get: { mark.isOn }, set: tick)).toggleStyle(TickStyle(isMixed: mark.isMixed)).frame(width: 19, alignment: .leading).clipped()
                .disabled(mark.isFixed).help(mark.why ?? "").opacity(entry.item == nil ? 0 : 1).accessibilityHidden(entry.item == nil)
            Button { act?() } label: {
                HStack(spacing: Space.s) {
                    Image(systemName: entry.symbol).font(.system(size: 10)).frame(width: 22, height: 22) // the colours of its bubble
                        .background(LinearGradient(colors: [light.color.opacity(isPlain ? 0.14 : 1), dark.color.opacity(isPlain ? 0.14 : 1)], startPoint: .topLeading, endPoint: .bottomTrailing), in: .circle)
                    Text(entry.name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                    Text(entry.size).font(Type.body).monospacedDigit().softText().fixedSize()
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).opacity(entry.canOpen ? isHot ? 1 : 0.55 : 0).offset(x: isHot && !reduced ? 2 : 0)
                }
                .frame(height: 40).contentShape(.rect)
            }
            .buttonStyle(.plain).allowsHitTesting(act != nil).help(entry.isPartial ? "Some of it could not be read, so it may be larger." : entry.name)
            .accessibilityLabel(entry.spoken).accessibilityHint(entry.canOpen ? "Opens it" : "")
            if let reveal {
                Button(action: reveal) { Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .semibold)).frame(width: 20, height: 24).contentShape(.rect) }
                    .buttonStyle(.plain).opacity(isHot ? 1 : 0.35).help("Show in Finder").accessibilityLabel("Show \(entry.name) in Finder")
            }
        }
        .frame(height: 40).padding(.leading, 10).padding(.trailing, reveal == nil ? 36 : 6)
        .background(alignment: .bottomLeading) { // its share of the folder
            GeometryReader { room in Capsule().fill(.white.opacity(0.32)).frame(width: max(2, (room.size.width - 78) * part), height: 2).offset(x: 39, y: room.size.height - 4) }
        }
        .background(.white.opacity(isHot ? 0.16 : 0), in: .rect(cornerRadius: 10, style: .continuous)).animation(.easeOut(duration: 0.15), value: isHot)
    }
}
