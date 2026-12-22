import SwiftUI

/// Everything inside the window. The host makes the model and puts this view in a window whose title bar is transparent
/// and whose content goes under it. It is drawn for 1200 x 740 and works down to `smallest`.
struct RootView: View {
    static let smallest = CGSize(width: 860, height: 600)
    let model: CareModel
    @Environment(\.accessibilityReduceMotion) private var reduced
    init(model: CareModel) { self.model = model }

    var body: some View {
        let theme = Theme.of(model.current), side = model.isCompact ? Space.rail : Space.sidebar
        ZStack(alignment: .topLeading) {
            Backdrop(theme: theme)
            ZStack(alignment: .bottom) {
                page.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.top, Space.titlebar)
                if model.showsButton { round.padding(.bottom, Space.l).transition(reduced ? .opacity : .scale(scale: 0.6).combined(with: .opacity)) }
            }
            .padding(.leading, side)
            .accessibilityHidden(model.manager != nil)
            titlebar.padding(.leading, side)
            Sidebar(model: model).frame(width: side, alignment: .leading)
            if let manager = model.manager {
                ReviewPage(model: model, manager: manager)
                    .padding(EdgeInsets(top: Space.s, leading: Space.rail, bottom: Space.s, trailing: Space.s))
                    .transition(reduced ? .opacity : .offset(x: 80).combined(with: .opacity))
            }
            toast
        }
        .ignoresSafeArea()
        .animation(Motion.slide(reduced), value: model.isCompact)
        .animation(Motion.slide(reduced), value: model.manager == nil)
        .animation(Motion.slide(reduced), value: model.showsButton)
        .environment(\.theme, theme)
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
        .frame(minWidth: Self.smallest.width, minHeight: Self.smallest.height)
    }

    @ViewBuilder private var page: some View {
        let id = model.current, state = model.here, place = "\(id) \(state.phase)"
        ZStack {
            Group {
                if id == .memory { MemorySlot(model: model) } else {
                    switch state.phase {
                    case .idle: StartPage(model: model, page: model.pages[id]!)
                    case .scan: ScanPage(model: model)
                    case .results: ResultsPage(model: model, page: model.pages[id]!)
                    case .done: DonePage(state: state, id: id)
                    }
                }
            }
            .id(place).transition(Motion.page(reduced))
        }
        .animation(.default, value: place)
    }

    private var round: some View {
        let state = model.here, button = model.button
        return RoundButton(title: button.rawValue, isRunning: button == .stop || button == .cleaning, fraction: state.fraction, isEnabled: model.canPress) { model.press() }
            .keyboardShortcut(button == .stop ? .cancelAction : .defaultAction)
    }

    private var titlebar: some View {
        ZStack {
            if model.current == .memory || model.here.phase != .idle { Text(model.pages[model.current]!.title).font(Type.strong).softText().accessibilityAddTraits(.isHeader) }
            if model.current != .memory, model.manager == nil, model.here.phase == .results || model.here.phase == .done {
                Button { model.startOver() } label: { Label("Start over", systemImage: "arrow.counterclockwise").font(Type.body).padding(.horizontal, Space.s).padding(.vertical, Space.xs).contentShape(.rect) }
                    .buttonStyle(.plain).softText().disabled(model.here.isRemoving)
                    .padding(.leading, Space.m).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity).frame(height: Space.titlebar).transition(.opacity)
    }

    private var toast: some View {
        ZStack {
            if let text = model.toast {
                Text(text).font(Type.body).lineLimit(4).multilineTextAlignment(.center).padding(.horizontal, Space.l).padding(.vertical, 12)
                    .background(.ultraThickMaterial, in: .rect(cornerRadius: 14, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.2)) }
                    .shadow(color: .black.opacity(0.35), radius: 18, y: 8).frame(maxWidth: 560)
                    .transition(reduced ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom).padding(.bottom, Space.underButton + Space.s).padding(.leading, Space.rail)
        .animation(Motion.slide(reduced), value: model.toast).allowsHitTesting(false)
        .onChange(of: model.toast) { _, text in if let text { AccessibilityNotification.Announcement(text).post() } }
    }
}

struct Sidebar: View {
    let model: CareModel
    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        VStack(spacing: 6) {
            ForEach(Array(SectionID.allCases.enumerated()), id: \.element) { n, id in
                if id == .memory { Spacer(minLength: Space.s) }
                Entry(model: model, id: id, selection: selection).keyboardShortcut(KeyEquivalent(Character("\(n + 1)")), modifiers: .command)
            }
        }
        .animation(Motion.slide(reduced), value: model.current)
        .padding(EdgeInsets(top: 60, leading: Space.m, bottom: Space.m, trailing: Space.m))
        .overlay(alignment: .trailing) { LinearGradient(colors: [.clear, .white.opacity(0.18), .clear], startPoint: .top, endPoint: .bottom).frame(width: 1).padding(.vertical, 70) }
        .accessibilityElement(children: .contain).accessibilityLabel("Sections")
    }

    private struct Entry: View {
        let model: CareModel, id: SectionID, selection: Namespace.ID
        @State private var isOver = false
        @Environment(\.accessibilityReduceMotion) private var reduced
        @Environment(\.colorSchemeContrast) private var contrast
        var body: some View {
            let isOn = model.current == id, title = model.pages[id]!.title, state = model.state(id)
            let isBusy = state.phase == .scan, isReady = state.phase == .results && !isOn
            Button { model.open(id) } label: {
                HStack(spacing: Space.m) {
                    EmblemPicture(id: id, size: 28).saturation(isOn ? 1 : 0.12).brightness(isOn ? 0 : 0.08).opacity(isOn || isOver ? 1 : 0.82)
                        .scaleEffect(isOn && !reduced ? 1.12 : 1)
                        .overlay(alignment: .topTrailing) {
                            ZStack {
                                if isBusy { Spinner().frame(width: 11, height: 11) }
                                if isReady { Circle().fill(.white).frame(width: 8, height: 8).shadow(color: .black.opacity(0.4), radius: 2).transition(.scale) }
                            }
                            .offset(x: 5, y: -3).animation(Motion.press(reduced), value: isReady)
                        }
                    Text(title).font(.system(size: 14, weight: isOn ? .semibold : .medium)).lineLimit(1).fixedSize().frame(width: model.isCompact ? 0 : nil, alignment: .leading)
                        .opacity(model.isCompact ? 0 : 1).blur(radius: model.isCompact && !reduced ? 6 : 0)
                }
                .padding(.leading, 14).frame(maxWidth: .infinity, alignment: .leading).frame(height: 46).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .background {
                let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                if isOn {
                    shape.fill(LinearGradient(colors: [.white.opacity(0.2), .white.opacity(0.09)], startPoint: .top, endPoint: .bottom))
                        .overlay { shape.strokeBorder(LinearGradient(colors: [.white.opacity(contrast == .increased ? 1 : 0.4), .white.opacity(contrast == .increased ? 1 : 0.08)], startPoint: .top, endPoint: .bottom)) }
                        .shadow(color: .black.opacity(0.18), radius: 8, y: 4).matchedGeometryEffect(id: "on", in: selection)
                } else if isOver { shape.fill(.white.opacity(0.07)) }
            }
            .onHover { isOver = $0 }.help(title)
            .accessibilityLabel(title).accessibilityValue(isBusy ? "Scanning" : isReady ? "Results ready" : "").accessibilityAddTraits(isOn ? .isSelected : [])
        }
    }
}
