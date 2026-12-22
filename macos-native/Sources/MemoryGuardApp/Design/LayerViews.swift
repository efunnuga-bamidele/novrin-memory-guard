import AppKit
import SwiftUI

/// A view whose motion is in Core Animation layers. It moves only while its window can be seen.
@MainActor class LayerView: NSView {
    private var watching: (any NSObjectProtocol)?
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layer?.masksToBounds = false }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let watching { NotificationCenter.default.removeObserver(watching) }
        watching = window.map { NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: $0, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshMotion() }
        } }
        refreshMotion()
    }
    override func layout() { super.layout(); CATransaction.begin(); CATransaction.setDisableActions(true); place(); CATransaction.commit() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); needsLayout = true }
    var isSeen: Bool { window?.occlusionState.contains(.visible) ?? false }
    var pixels: Double { Double(window?.backingScaleFactor ?? 2) }
    final func refreshMotion() { stopMotion(); if isSeen { startMotion() } }
    /// Puts the layers where they belong.
    func place() {}
    func startMotion() {}
    func stopMotion() {}
}

private func loop(_ path: String, _ values: [Double], _ seconds: Double, times: Float, at keys: [NSNumber]? = nil) -> CAKeyframeAnimation {
    let a = CAKeyframeAnimation(keyPath: path)
    a.values = values; a.keyTimes = keys; a.duration = seconds; a.repeatCount = times
    a.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: values.count - 1)
    return a
}
/// One of the forever-turning things. Only used while something is really running.
private func turn(_ seconds: Double, times: Float = .infinity) -> CABasicAnimation {
    let a = CABasicAnimation(keyPath: "transform.rotation.z")
    a.fromValue = 0; a.toValue = -2 * Double.pi; a.duration = seconds; a.repeatCount = times
    return a
}

// MARK: The emblem

/// `idle` floats for about 24 seconds, ends at rest and starts again when the pointer comes near.
enum EmblemMood { case still, idle, scanning, finished }

struct Emblem: View {
    let id: SectionID
    var mood = EmblemMood.still
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View { EmblemLayers(id: id, mood: reduced ? .still : mood).aspectRatio(1, contentMode: .fit).accessibilityHidden(true) }
}

/// A small emblem that never moves by itself: a plain picture.
struct EmblemPicture: View {
    let id: SectionID
    let size: Double
    @Environment(\.displayScale) private var scale
    var body: some View {
        ZStack {
            ForEach(id == .performance ? [EmblemArt.Part.body, .glyph, .needle] : [.body, .glyph], id: \.self) { part in
                if let image = EmblemArt.image(id, part, points: size, scale: scale) { Image(decorative: image, scale: 1).resizable().interpolation(.high) }
            }
        }
        .frame(width: size * EmblemArt.canvas / EmblemArt.box, height: size * EmblemArt.canvas / EmblemArt.box)
        .padding(-size * EmblemArt.margin / EmblemArt.box)
        .accessibilityHidden(true)
    }
}

private struct EmblemLayers: NSViewRepresentable {
    let id: SectionID, mood: EmblemMood
    func makeNSView(context: Context) -> EmblemView { EmblemView(id, mood) }
    func updateNSView(_ view: EmblemView, context: Context) { view.show(id, mood) }
}

private final class EmblemView: LayerView {
    private var id: SectionID, mood: EmblemMood
    private let halo = CAGradientLayer(), solid = CATransformLayer(), glass = CALayer(), sheenClip = CALayer(), sheenMask = CALayer()
    private let sheen = CAGradientLayer(), glyph = CALayer(), needle = CALayer(), sparks = CALayer()
    private var unit: Double { bounds.width / EmblemArt.box }

    init(_ id: SectionID, _ mood: EmblemMood) {
        self.id = id; self.mood = mood
        super.init(frame: .zero)
        halo.type = .radial; halo.startPoint = CGPoint(x: 0.5, y: 0.5); halo.endPoint = CGPoint(x: 1, y: 1)
        sheen.startPoint = CGPoint(x: 0, y: 0.5); sheen.endPoint = CGPoint(x: 1, y: 0.5)
        sheen.colors = [CGColor(gray: 1, alpha: 0), CGColor(gray: 1, alpha: 0.42), CGColor(gray: 1, alpha: 0)]
        sheen.transform = CATransform3DMakeRotation(-0.3, 0, 0, 1)
        sheenClip.mask = sheenMask; sheenClip.addSublayer(sheen)
        // The glyph floats in front of the glass, so a tilt moves it across the body.
        sheenClip.zPosition = 1; glyph.zPosition = 26; needle.zPosition = 34; needle.anchorPoint = CGPoint(x: 0.5, y: 1 - (EmblemArt.margin + 149) / EmblemArt.canvas)
        for l in [glass, sheenClip, glyph, needle] { solid.addSublayer(l) }
        for l in [glass, glyph, needle] { l.minificationFilter = .trilinear }
        for l in [halo, sparks, solid] { layer?.addSublayer(l) }
        halo.zPosition = -160; sparks.zPosition = -80 // clear of the tilting glass, which would otherwise cut through them
        var depth = CATransform3DIdentity; depth.m34 = -1 / 900; layer?.sublayerTransform = depth
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    func show(_ id: SectionID, _ mood: EmblemMood) {
        let changed = id != self.id
        guard changed || mood != self.mood else { return }
        self.id = id; self.mood = mood
        if changed {
            if mood != .still { let fade = CATransition(); fade.duration = 0.45; fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut); layer?.add(fade, forKey: "swap") }
            needsLayout = true
        }
        refreshMotion()
    }
    override func mouseEntered(with event: NSEvent) { if mood == .idle, solid.animation(forKey: "sway") == nil { refreshMotion() } }

    override func place() {
        let theme = Theme.of(id), middle = CGPoint(x: bounds.midX, y: bounds.midY), side = EmblemArt.canvas * unit
        halo.frame = bounds.insetBy(dx: -bounds.width * 0.28, dy: -bounds.height * 0.28)
        halo.colors = [theme.accent.cg(0.42), theme.accent.cg(0.13), theme.accent.cg(0)]; halo.locations = [0, 0.45, 0.72]
        solid.position = middle; solid.bounds = CGRect(x: 0, y: 0, width: side, height: side); sparks.position = middle
        for (l, part) in [(glass, EmblemArt.Part.body), (sheenMask, .silhouette), (glyph, .glyph), (needle, .needle)] {
            l.bounds = solid.bounds; l.position = CGPoint(x: side / 2, y: side * (l === needle ? l.anchorPoint.y : 0.5))
            l.contents = part == .needle && id != .performance ? nil : EmblemArt.image(id, part, points: bounds.width, scale: pixels)
        }
        sheenClip.frame = solid.bounds
        sheen.bounds = CGRect(x: 0, y: 0, width: 62 * unit, height: side * 1.4); sheen.position = CGPoint(x: -60 * unit, y: side / 2)
    }
    override func stopMotion() { for l in [solid, glyph, sheen, halo, needle] { l.removeAllAnimations() }; sparks.sublayers?.forEach { $0.removeFromSuperlayer() } }
    override func startMotion() {
        let busy = mood == .scanning, times: (Float) -> Float = { busy ? .infinity : $0 }
        switch mood {
        case .still: return
        case .finished: burst(); fallthrough
        case .idle, .scanning:
            let far = busy ? 0.42 : 0.13
            solid.add(loop("transform.rotation.y", [0, far, 0, -far, 0], busy ? 4.4 : 8, times: times(3)), forKey: "sway")
            solid.add(loop("transform.rotation.x", [0, -far * 0.7, far * 0.7, 0], busy ? 3.7 : 12, times: times(2)), forKey: "nod")
            solid.add(loop("transform.translation.y", [0, 7, -5, 0], 6, times: times(4)), forKey: "float")
            glyph.add(loop("transform.translation.y", [0, 6, -3, 0], busy ? 2 : 4, times: times(6)), forKey: "bob")
            halo.add(loop("opacity", [1, 0.68, 1], busy ? 2.2 : 6, times: times(4)), forKey: "breathe")
            let across = (EmblemArt.canvas + 130) * unit
            sheen.add(loop("transform.translation.x", [0, 0, across], busy ? 2.4 : 6, times: times(4), at: [0, 0.5, 1]), forKey: "sheen")
            if id == .performance { needle.add(loop("transform.rotation.z", [0, 0.85, -0.38, 0.4, 0], busy ? 2.6 : 6, times: times(4)), forKey: "swing") }
        }
    }
    private func burst() {
        solid.add({ let s = CASpringAnimation(keyPath: "transform.scale"); s.fromValue = 0.7; s.toValue = 1; s.damping = 9; s.stiffness = 130; s.duration = s.settlingDuration; return s }(), forKey: "land")
        for n in 0..<18 {
            let dot = CALayer(), size = n % 3 == 0 ? 9.0 : 5.5, angle = Double(n) / 18 * 2 * .pi, far = bounds.width * (n % 2 == 0 ? 1.08 : 0.84)
            dot.bounds = CGRect(x: 0, y: 0, width: size, height: size); dot.cornerRadius = size / 2; dot.opacity = 0
            dot.backgroundColor = n % 2 == 0 ? Theme.of(id).accent.cg() : CGColor(gray: 1, alpha: 1)
            let move = CABasicAnimation(keyPath: "position"), fade = CABasicAnimation(keyPath: "opacity"), both = CAAnimationGroup()
            move.fromValue = CGPoint(x: cos(angle) * far * 0.35, y: sin(angle) * far * 0.35); move.toValue = CGPoint(x: cos(angle) * far, y: sin(angle) * far)
            fade.fromValue = 1; fade.toValue = 0
            both.animations = [move, fade]; both.duration = 1.2; both.timingFunction = CAMediaTimingFunction(controlPoints: 0.1, 0.8, 0.3, 1)
            both.beginTime = CACurrentMediaTime() + 0.12; dot.add(both, forKey: "fly"); sparks.addSublayer(dot)
        }
    }
}

// MARK: The light behind everything

struct Backdrop: View {
    let theme: Theme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View { BackdropLayers(theme: theme, strong: contrast == .increased, seconds: reduced ? 0.25 : 0.8).ignoresSafeArea().accessibilityHidden(true) }
}
private struct BackdropLayers: NSViewRepresentable {
    let theme: Theme, strong: Bool, seconds: Double
    func makeNSView(context: Context) -> BackdropView { let v = BackdropView(frame: .zero); v.show(theme, strong, 0); return v }
    func updateNSView(_ view: BackdropView, context: Context) { view.show(theme, strong, seconds) }
}
private final class BackdropView: LayerView {
    private let base = CAGradientLayer(), left = CAGradientLayer(), right = CAGradientLayer(), top = CAGradientLayer(), grain = CALayer()
    private var shown: (Theme, Bool)?
    override init(frame: NSRect) {
        super.init(frame: frame)
        layer?.masksToBounds = true
        base.startPoint = CGPoint(x: 0, y: 1); base.endPoint = CGPoint(x: 1, y: 0)
        for (l, from, to) in [(left, CGPoint(x: 0.3, y: 0.66), CGPoint(x: 1.02, y: 1.5)), (right, CGPoint(x: 0.96, y: 0), CGPoint(x: 1.72, y: 0.9)), (top, CGPoint(x: 0.36, y: 1.08), CGPoint(x: 0.82, y: 1.5))] {
            l.type = .radial; l.startPoint = from; l.endPoint = to
        }
        // Fine noise, so that the wide gradients show no bands.
        let side = 128, noise = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 2, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceWhite, bytesPerRow: side * 2, bitsPerPixel: 16)
        if let noise, let data = noise.bitmapData {
            for n in 0..<(side * side) { let a = UInt8.random(in: 0...9); data[2 * n] = Bool.random() ? a : 0; data[2 * n + 1] = a }
            let image = NSImage(size: NSSize(width: side / 2, height: side / 2)); image.addRepresentation(noise)
            grain.backgroundColor = NSColor(patternImage: image).cgColor
        }
        for l in [base, left, right, top, grain] { layer?.addSublayer(l) }
    }
    override func place() { for l in [base, left, right, top, grain] { l.frame = bounds } }
    func show(_ t: Theme, _ strong: Bool, _ seconds: Double) {
        if let shown, shown == (t, strong) { return }
        shown = (t, strong)
        let k = strong ? 0.4 : 1.0
        for (l, colors) in [(base, [t.base.cg(), t.deep.cg()]), (left, [t.glow.cg(k), t.glow.cg(0.5 * k), t.glow.cg(0)]), (right, [t.glow.cg(0.6 * k), t.base.cg(0.4 * k), t.base.cg(0)]), (top, [t.accent.cg(0.2 * k), t.accent.cg(0)])] {
            let old = l.presentation()?.colors ?? l.colors
            CATransaction.begin(); CATransaction.setDisableActions(true); l.colors = colors; CATransaction.commit()
            guard seconds > 0, let old else { continue }
            let a = CABasicAnimation(keyPath: "colors"); a.fromValue = old; a.toValue = colors; a.duration = seconds; a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            l.add(a, forKey: "colors")
        }
    }
}

// MARK: The ring and the light round the big button

struct RingLight: NSViewRepresentable {
    let theme: Theme, isRunning: Bool, fraction: Double?, reduced: Bool
    func makeNSView(context: Context) -> RingLightView { RingLightView(frame: .zero) }
    func updateNSView(_ view: RingLightView, context: Context) { view.show(self) }
}
final class RingLightView: LayerView {
    private let aura = CAGradientLayer(), soft = CAGradientLayer(), track = CAShapeLayer(), ring = CAShapeLayer()
    private var state: RingLight?
    override init(frame: NSRect) {
        super.init(frame: frame)
        aura.type = .conic; aura.startPoint = CGPoint(x: 0.5, y: 0.5); aura.endPoint = CGPoint(x: 0.5, y: 0)
        soft.type = .radial; soft.startPoint = CGPoint(x: 0.5, y: 0.5); soft.endPoint = CGPoint(x: 1, y: 1)
        soft.colors = [CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 0.75), CGColor(gray: 0, alpha: 0.2), CGColor(gray: 0, alpha: 0)]; soft.locations = [0, 0.56, 0.8, 1]; aura.mask = soft
        track.strokeColor = CGColor(gray: 1, alpha: 0.4); track.lineWidth = 1.5
        ring.strokeColor = CGColor(gray: 1, alpha: 1); ring.lineWidth = 4; ring.lineCap = .round; ring.strokeEnd = 0; ring.opacity = 0
        for l in [track, ring] { l.fillColor = nil }
        for l in [aura, track, ring] { layer?.addSublayer(l) }
    }
    override func place() {
        aura.frame = bounds.insetBy(dx: -36, dy: -36); soft.frame = aura.bounds
        let circle = CGMutablePath(); circle.addArc(center: CGPoint(x: bounds.midX, y: bounds.midY), radius: bounds.width / 2 - 2, startAngle: .pi / 2, endAngle: -1.5 * .pi, clockwise: true)
        for l in [track, ring] { l.frame = bounds; l.path = circle }
    }
    func show(_ new: RingLight) {
        let old = state; state = new
        let t = new.theme
        CATransaction.begin(); CATransaction.setAnimationDuration(0.45)
        aura.colors = [t.accent, 0xFF7A6B, t.glow, 0x7A8BFF, t.accent].map { (h: Hex) in h.cg() }
        aura.opacity = new.isRunning ? 0.8 : 0.5
        ring.opacity = new.isRunning ? 1 : 0
        ring.strokeEnd = !new.isRunning ? 0 : new.fraction.map { max(0.02, min(1, $0)) } ?? 0.26
        CATransaction.commit()
        if old?.isRunning != new.isRunning || (old?.fraction == nil) != (new.fraction == nil) || old?.theme != new.theme { refreshMotion() }
    }
    override func stopMotion() { aura.removeAnimation(forKey: "turn"); ring.removeAnimation(forKey: "turn") }
    override func startMotion() {
        guard let state, !state.reduced else { return }
        aura.add(state.isRunning ? turn(2.6) : turn(8, times: 3), forKey: "turn")
        if state.isRunning, state.fraction == nil { ring.add(turn(1.1), forKey: "turn") }
    }
}

/// A small turning arc.
struct Spinner: NSViewRepresentable {
    var color = CGColor(gray: 1, alpha: 1)
    func makeNSView(context: Context) -> SpinnerView { SpinnerView(color) }
    func updateNSView(_ view: SpinnerView, context: Context) {}
}
final class SpinnerView: LayerView {
    private let arc = CAShapeLayer()
    init(_ color: CGColor) { super.init(frame: .zero); arc.fillColor = nil; arc.strokeColor = color; arc.lineWidth = 2; arc.lineCap = .round; arc.strokeEnd = 0.7; layer?.addSublayer(arc) }
    override func place() { arc.frame = bounds; arc.path = CGPath(ellipseIn: bounds.insetBy(dx: 1, dy: 1), transform: nil) }
    override func stopMotion() { arc.removeAllAnimations() }
    override func startMotion() { arc.add(turn(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 3 : 0.9), forKey: "turn") }
}
