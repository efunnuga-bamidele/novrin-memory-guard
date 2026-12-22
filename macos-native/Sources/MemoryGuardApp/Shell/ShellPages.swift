import CareCore
import SwiftUI

struct StartPage: View {
    let model: CareModel
    let page: any SectionPage
    @Environment(\.theme) private var theme
    var body: some View {
        GeometryReader { room in
            HStack(spacing: min(84, room.size.width * 0.07)) {
                Emblem(id: page.id, mood: .idle).frame(width: min(max(200, room.size.width * 0.35), 340))
                VStack(alignment: .leading, spacing: 0) {
                    Text(page.title).font(Type.display).tracking(-0.4).lineLimit(1).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader).arrives(0)
                    Text(page.tagline).font(Type.tagline).lineSpacing(3).softText().fixedSize(horizontal: false, vertical: true).padding(.top, 10).padding(.bottom, 28).arrives(1)
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(Array(page.features.enumerated()), id: \.offset) { n, feature in
                            HStack(spacing: Space.m) { Bullet(); Text(feature).font(Type.feature).fixedSize(horizontal: false, vertical: true) }.accessibilityElement(children: .combine).arrives(n + 2)
                        }
                    }
                    if let more = page.startView(model) { more.padding(.top, Space.l).arrives(6) }
                    if let error = model.state(page.id).error {
                        Label(error, systemImage: "exclamationmark.triangle.fill").font(Type.body).padding(.horizontal, Space.m).padding(.vertical, 10)
                            .glassPanel(radius: 12).padding(.top, 26).arrives(6)
                    }
                }
                .frame(maxWidth: 400, alignment: .leading)
            }
            .padding(.horizontal, Space.xl).frame(width: room.size.width, height: max(0, room.size.height - Space.underButton + 24))
        }
    }
    private struct Bullet: View {
        @Environment(\.theme) private var theme
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
            Image(systemName: "checkmark").font(.system(size: 11.5, weight: .heavy)).foregroundStyle(theme.deep.color).frame(width: 27, height: 27)
                .background(LinearGradient(colors: [theme.accent.color, theme.accent.color.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing), in: shape)
                .overlay { shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.9), .clear], startPoint: .top, endPoint: .bottom)) }
                .shadow(color: theme.deep.color.opacity(0.4), radius: 5, y: 3).accessibilityHidden(true)
        }
    }
}

struct ScanPage: View {
    let model: CareModel
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        let state = model.here, shown = state.showing ?? model.current
        VStack(spacing: 0) {
            Emblem(id: shown, mood: .scanning).frame(maxWidth: 270).padding(.bottom, 44)
            Text(model.pages[shown]!.verb).font(.system(size: 34, weight: .light)).id(shown).transition(Motion.page(reduced)).accessibilityAddTraits(.updatesFrequently)
            Text(state.progressText.isEmpty ? " " : state.progressText).font(Type.body).softText().lineLimit(1).truncationMode(.middle).frame(maxWidth: 560).padding(.top, 10)
            if model.current == .smart {
                HStack(spacing: Space.s) { // how far the five checks are
                    ForEach(Array(SectionID.smartParts.enumerated()), id: \.element) { n, id in
                        Capsule().fill(.white.opacity(n < state.step ? 0.9 : n == state.step ? 0.6 : 0.2)).frame(width: n == state.step ? 26 : 8, height: 8)
                    }
                }
                .animation(Motion.slide(reduced), value: state.step).padding(.top, 22)
                .accessibilityElement().accessibilityLabel("Check \(state.step + 1) of \(SectionID.smartParts.count)")
            }
        }
        .animation(.default, value: shown)
        .padding(.horizontal, Space.xl).padding(.bottom, Space.underButton).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A page that is centred when it fits and scrolls when it does not.
struct CentredScroll<Content: View>: View {
    var bottom = Space.underButton
    @ViewBuilder let content: Content
    var body: some View {
        GeometryReader { room in
            ScrollView {
                content.padding(.horizontal, 36).padding(.top, Space.s).padding(.bottom, bottom).frame(maxWidth: .infinity, minHeight: room.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .mask { // what scrolls under the round button fades out before it
                VStack(spacing: 0) { Color.black; if bottom >= Space.underButton { LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 40); Color.clear.frame(height: Space.underButton - 24) } }
            }
        }
    }
}

struct ResultsPage: View {
    let model: CareModel
    let page: any SectionPage
    var body: some View {
        let state = model.state(page.id), isSmart = page.id == .smart
        let result = state.result ?? CareResult(groups: []), summary = isSmart ? model.smartVerdict : page.summary(result)
        CentredScroll(bottom: page.canClean ? Space.underButton : Space.xl) {
            VStack(spacing: 26) {
                VStack(spacing: 7) {
                    Text(summary.headline).font(Type.headline).accessibilityAddTraits(.isHeader)
                    Text(state.isRemoving ? (state.progressText.isEmpty ? "Removing…" : state.progressText) : summary.sub).font(.system(size: 14)).softText().lineLimit(2).contentTransition(.opacity)
                }
                .multilineTextAlignment(.center).arrives(0)
                Group {
                    if isSmart { SmartTiles(model: model) }
                    else if let own = page.resultsView(result, model) { own }
                    else { Tiles(tiles: page.tiles(result), result: result, id: page.id, model: model) }
                }
                .disabled(state.isRemoving).opacity(state.isRemoving ? 0.55 : 1).animation(.easeOut(duration: 0.25), value: state.isRemoving)
                Unchecked(result: result).arrives(6)
            }
            .frame(maxWidth: 1080)
        }
    }
}

/// What could not be checked, with the way to allow it.
struct Unchecked: View {
    let result: CareResult
    @State private var isOpen = false
    @Environment(\.shellActions) private var actions
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        if let title = Look.unchecked(result) {
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(spacing: Space.m) {
                    Button { isOpen.toggle() } label: {
                        HStack(spacing: Space.s) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                            Text(title).font(Type.strong)
                            if !result.limits.isEmpty { Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).rotationEffect(.degrees(isOpen ? 90 : 0)) }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain).disabled(result.limits.isEmpty).accessibilityValue(isOpen ? "Expanded" : "Collapsed")
                    if Look.needsPrivacy(result) { Button("Open Privacy settings") { actions.openPrivacy(.disk) }.buttonStyle(ChipButtonStyle()) }
                }
                if isOpen { Reasons(lines: result.limits) }
            }
            .padding(.leading, Space.m).padding(.trailing, Look.needsPrivacy(result) ? Space.s : Space.m).padding(.vertical, Space.s).glassPanel(radius: 23)
            .animation(Motion.slide(reduced), value: isOpen)
        }
    }
}
struct Reasons: View {
    let lines: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 6) { ForEach(Array(lines.enumerated()), id: \.offset) { Text($0.element).fixedSize(horizontal: false, vertical: true) } }
            .font(Type.body).softText().frame(maxWidth: 560, alignment: .leading).padding(.bottom, Space.xs).transition(.opacity)
    }
}

/// A section's tiles in full rows.
struct Tiles: View {
    let tiles: [Tile], result: CareResult, id: SectionID, model: CareModel
    @State private var width = 1000.0
    @Environment(\.shellActions) private var actions
    var body: some View {
        let rows = Look.rows(tiles, columns: max(1, Int((width + Space.m) / (260 + Space.m))))
        VStack(spacing: Space.m) {
            ForEach(Array(rows.enumerated()), id: \.offset) { line, row in
                HStack(spacing: Space.m) {
                    ForEach(Array(row.enumerated()), id: \.element.id) { n, tile in
                        TileCard(emblem: id, title: tile.title, sub: tile.sub, isWide: tile.isWide, isUnread: Look.isUnread(tile, result), height: tile.isWide ? 0 : rows.count > 2 ? 160 : 186) {
                            ForEach(Array(tile.buttons.enumerated()), id: \.offset) { _, button in
                                Button(button.title) { press(button.action) }.buttonStyle(ChipButtonStyle())
                                    .accessibilityLabel(tile.buttons.count == 1 ? "\(button.title), \(tile.title)" : button.title)
                            }
                        }
                        .arrives(line * 2 + n + 1)
                    }
                }
            }
        }
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
    }
    private func press(_ action: Tile.Action) {
        switch action {
        case .review(let groups): model.review(id, groups: groups)
        case .act(let name): Task { await model.act(id, name) }
        case .privacy(let pane): actions.openPrivacy(pane)
        case .rescan: model.scan(id)
        case .run(let act): act()
        }
    }
}

/// One glass tile: the emblem in the corner, the words, and its buttons.
struct TileCard<Buttons: View>: View {
    let emblem: SectionID
    var name: String?
    let title: String, sub: String
    var isWide = false, isUnread = false
    var height = 186.0
    @ViewBuilder let buttons: Buttons
    @State private var isOver = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let name { Text(name).font(Type.strong).softText() }
            if !isWide { Spacer(minLength: 0) }
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if isUnread { Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 13)).foregroundStyle(.yellow).accessibilityLabel("Not fully checked") }
                Text(title).font(Type.tileTitle).lineLimit(2).minimumScaleFactor(0.85)
            }
            Text(sub).font(Type.body).softText().lineLimit(3).fixedSize(horizontal: false, vertical: true).padding(.top, Space.xs)
            Flow { buttons }.frame(maxWidth: .infinity, minHeight: 30, alignment: .leading).padding(.top, Space.m)
        }
        .padding(18).padding(.trailing, isWide ? 90 : 0)
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: isWide ? nil : height, alignment: .topLeading)
        .background(alignment: .topTrailing) {
            EmblemPicture(id: emblem, size: height < 186 ? 84 : 104).rotationEffect(.degrees(isOver && !reduced ? -7 : 0)).scaleEffect(isOver && !reduced ? 1.07 : 1)
                .offset(x: isOver && !reduced ? 12 : 20, y: isOver && !reduced ? -14 : -22)
        }
        .clipShape(.rect(cornerRadius: Space.tileRadius, style: .continuous))
        .glassPanel(lift: isOver ? 1 : 0)
        .animation(reduced ? .easeOut(duration: 0.15) : .spring(response: 0.5, dampingFraction: 0.62), value: isOver)
        .onHover { isOver = $0 }.accessibilityElement(children: .contain)
    }
}

struct SmartTiles: View {
    let model: CareModel
    @State private var width = 1000.0
    var body: some View {
        let parts = SectionID.smartParts.map { Tile(title: $0.rawValue, sub: "") }
        VStack(spacing: Space.m) {
            ForEach(Array(Look.rows(parts, columns: width > 700 ? 3 : 2).enumerated()), id: \.offset) { line, row in
                HStack(spacing: Space.m) {
                    ForEach(Array(row.enumerated()), id: \.element.id) { n, tile in card(SectionID(rawValue: tile.title)!).arrives(line * 3 + n + 1) }
                }
            }
        }
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
    }
    private func card(_ id: SectionID) -> some View {
        let answer = model.smartAnswer(id), smart = model.state(.smart), result = model.state(id).result, title = model.pages[id]!.title
        return TileCard(emblem: id, name: title, title: answer?.value ?? "Not checked", sub: answer?.sub ?? smart.failures[id] ?? "",
                        isUnread: result.map { Look.unchecked($0) != nil } ?? true) {
            HStack {
                if let answer, !answer.ids.isEmpty {
                    Toggle(isOn: Binding(get: { !smart.off.contains(id) }, set: { if $0 { smart.off.remove(id) } else { smart.off.insert(id) } })) { Text("Include").font(Type.body) }
                        .toggleStyle(TickStyle()).accessibilityLabel("Include \(title)")
                    Spacer().frame(width: Space.s)
                }
                if answer != nil { Button("Review") { model.open(id) }.buttonStyle(ChipButtonStyle()).accessibilityLabel("Review, \(title)") }
            }
        }
    }
}

struct DonePage: View {
    let state: SectionState
    let id: SectionID
    @State private var showsFailures = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        if let finish = state.finish {
            CentredScroll {
                VStack(spacing: 0) {
                    Emblem(id: id, mood: .finished).frame(width: 210).padding(.bottom, 40)
                    CountingSize(bytes: finish.report.bytes, text: { ByteText.short($0) }).font(Type.number)
                    Text(finish.trashed ? "removed. Items in the Trash take up space until you empty it." : "cleaned up").font(Type.tagline).softText().padding(.top, Space.xs)
                    if !finish.report.failed.isEmpty {
                        VStack(alignment: .leading, spacing: Space.s) {
                            Button { showsFailures.toggle() } label: {
                                Label("\(Rules.plural(finish.report.failed.count, "item")) could not be removed", systemImage: showsFailures ? "chevron.down" : "chevron.right").font(Type.strong).contentShape(.rect)
                            }
                            .buttonStyle(.plain).accessibilityValue(showsFailures ? "Expanded" : "Collapsed")
                            if showsFailures { Reasons(lines: finish.report.failed.prefix(50).map { "\($0.name): \($0.reason)" }) }
                        }
                        .padding(.horizontal, Space.l).padding(.vertical, 12).glassPanel(radius: 16).padding(.top, Space.l)
                        .animation(Motion.slide(reduced), value: showsFailures).onAppear { showsFailures = finish.report.failed.count <= 3 }
                    }
                }
            }
        }
    }
}
