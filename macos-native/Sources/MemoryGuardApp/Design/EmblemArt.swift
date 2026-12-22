import AppKit

/// Novrin's own emblems: a thick glass body in the section's colour with a glyph floating in front of it.
/// Drawn once into images; the layers only move them.
@MainActor enum EmblemArt {
    enum Part: String { case body, silhouette, glyph, needle }
    /// The drawing is 240 x 240, y down, with room round it for the shadow.
    static let box = 240.0, margin = 36.0
    static var canvas: Double { box + 2 * margin }

    private static let cache: NSCache<NSString, CGImage> = { let c = NSCache<NSString, CGImage>(); c.totalCostLimit = 24_000_000; return c }()

    /// `points`: the width of the 240 box on screen.
    static func image(_ id: SectionID, _ part: Part, points: Double, scale: Double) -> CGImage? {
        let wanted = points * scale * canvas / box, pixels = [96, 320, 640, 1024].first { Double($0) >= wanted } ?? 1024
        let key = "\(id.rawValue) \(part.rawValue) \(pixels)" as NSString
        if let made = cache.object(forKey: key) { return made }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let k = Double(pixels) / canvas
        ctx.translateBy(x: 0, y: Double(pixels)); ctx.scaleBy(x: k, y: -k); ctx.translateBy(x: margin, y: margin)
        draw(id, part, ctx, k)
        guard let image = ctx.makeImage() else { return nil }
        cache.setObject(image, forKey: key, cost: pixels * pixels * 4)
        return image
    }

    private static func draw(_ id: SectionID, _ part: Part, _ ctx: CGContext, _ k: Double) {
        let c = colors(id), body = body(id)
        switch part {
        case .silhouette: ctx.addPath(body); ctx.setFillColor(.white); ctx.fillPath()
        case .glyph: drawGlyph(glyph(id), c, ctx, k)
        case .needle: drawGlyph([Stroke(needle)], c, ctx, k)
        case .body:
            ctx.saveGState() // the shadow it casts
            ctx.setShadow(offset: CGSize(width: 0, height: -16 * k), blur: 22 * k, color: c.deep.cg(0.8))
            ctx.translateBy(x: 0, y: 10); ctx.addPath(body); ctx.setFillColor(c.deep.cg()); ctx.fillPath()
            ctx.restoreGState()
            for depth in stride(from: 12.0, through: 1, by: -1) { // the thickness of the glass, lighter towards the face
                ctx.saveGState(); ctx.translateBy(x: 0, y: depth); ctx.addPath(body)
                ctx.setFillColor(c.deep.cg()); ctx.fillPath()
                ctx.addPath(body); ctx.setFillColor(c.main.cg(0.55 * (1 - depth / 13))); ctx.fillPath()
                ctx.restoreGState()
            }
            ctx.saveGState(); ctx.addPath(body); ctx.clip()
            linear(ctx, [(0, c.light.cg()), (0.42, c.main.cg()), (1, c.deep.cg())], CGPoint(x: 55, y: 8), CGPoint(x: 180, y: 236))
            radial(ctx, c.light.cg(0.7), CGPoint(x: 158, y: 226), 105) // light gathered at the bottom, as in real glass
            radial(ctx, CGColor(gray: 1, alpha: 0.62), CGPoint(x: 96, y: 10), 128)
            ctx.setShadow(offset: .zero, blur: 16 * k, color: c.deep.cg(0.75)) // the edge darkens where the glass is thickest
            ctx.addPath(body); ctx.setStrokeColor(c.deep.cg(0.4)); ctx.setLineWidth(5); ctx.strokePath()
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            // A crescent of light along the upper left edge: the body less the same body moved down and right.
            var move = CGAffineTransform(translationX: 5, y: 8)
            if let moved = body.copy(using: &move) {
                ctx.addPath(body.subtracting(moved)); ctx.clip()
                linear(ctx, [(0, CGColor(gray: 1, alpha: 0.85)), (1, CGColor(gray: 1, alpha: 0))], CGPoint(x: 50, y: 20), CGPoint(x: 190, y: 150))
            }
            ctx.restoreGState()
            ctx.saveGState(); ctx.addPath(body); ctx.setLineWidth(2.5); ctx.replacePathWithStrokedPath(); ctx.clip()
            linear(ctx, [(0, CGColor(gray: 1, alpha: 0.95)), (0.45, CGColor(gray: 1, alpha: 0.14)), (1, c.light.cg(0.9))], CGPoint(x: 30, y: 20), CGPoint(x: 210, y: 220))
            ctx.restoreGState()
        }
    }

    private struct Stroke {
        let path: CGPath, alpha: Double
        init(_ path: CGPath, _ alpha: Double = 1) { self.path = path; self.alpha = alpha }
    }
    private static func drawGlyph(_ parts: [Stroke], _ c: (light: Hex, main: Hex, deep: Hex), _ ctx: CGContext, _ k: Double) {
        for part in parts {
            ctx.saveGState(); ctx.setAlpha(part.alpha)
            ctx.setShadow(offset: CGSize(width: 0, height: -9 * k), blur: 14 * k, color: c.deep.cg(0.85))
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.addPath(part.path); ctx.clip()
            linear(ctx, [(0, CGColor(gray: 1, alpha: 1)), (0.35, CGColor(gray: 1, alpha: 1)), (1, c.light.cg())], CGPoint(x: 0, y: 72), CGPoint(x: 0, y: 178))
            ctx.endTransparencyLayer(); ctx.restoreGState()
        }
    }
    private static func gradient(_ stops: [(Double, CGColor)]) -> CGGradient {
        CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map(\.1) as CFArray, locations: stops.map { CGFloat($0.0) })!
    }
    private static func linear(_ ctx: CGContext, _ stops: [(Double, CGColor)], _ from: CGPoint, _ to: CGPoint) {
        ctx.drawLinearGradient(gradient(stops), start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    private static func radial(_ ctx: CGContext, _ color: CGColor, _ at: CGPoint, _ radius: Double) {
        ctx.drawRadialGradient(gradient([(0, color), (1, color.copy(alpha: 0)!)]), startCenter: at, startRadius: 0, endCenter: at, endRadius: radius, options: [])
    }

    private static func colors(_ id: SectionID) -> (light: Hex, main: Hex, deep: Hex) {
        switch id {
        case .smart: (0xFFC2F4, 0xC02BD0, 0x4A0F86)
        case .cleanup: (0xC9FFB0, 0x2F9E4B, 0x0C4527)
        case .protection: (0xFFB3D6, 0xD1286F, 0x5C0C38)
        case .performance: (0xFFE08A, 0xE2761B, 0x6B2408)
        case .apps: (0xB5E4FF, 0x2276DF, 0x122A86)
        case .clutter: (0xB8FFF0, 0x1F9C93, 0x0B4450)
        case .lens: (0xCBB8FF, 0x6236E0, 0x210D6E)
        case .memory: (0xA5BDFF, 0x3554D1, 0x16206B)
        }
    }

    // MARK: The shapes

    private static func make(_ draw: (CGMutablePath) -> Void) -> CGPath { let p = CGMutablePath(); draw(p); return p }
    private static func P(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }
    private static func round(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double) -> CGPath {
        CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
    }
    private static func circle(_ x: Double, _ y: Double, _ r: Double) -> CGPath { CGPath(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r), transform: nil) }
    private static func wide(_ path: CGPath, _ width: Double) -> CGPath { path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10) }

    private static func body(_ id: SectionID) -> CGPath {
        switch id {
        case .smart: return circle(120, 116, 94)
        case .cleanup: return make { p in // a drop
            p.move(to: P(120, 18)); p.addCurve(to: P(204, 142), control1: P(136, 52), control2: P(204, 92))
            p.addCurve(to: P(120, 214), control1: P(204, 184), control2: P(168, 214)); p.addCurve(to: P(36, 142), control1: P(72, 214), control2: P(36, 184))
            p.addCurve(to: P(120, 18), control1: P(36, 92), control2: P(104, 52)); p.closeSubpath()
        }
        case .protection: return make { p in // a shield
            p.move(to: P(120, 20)); p.addCurve(to: P(206, 46), control1: P(146, 38), control2: P(176, 46))
            p.addCurve(to: P(120, 214), control1: P(210, 124), control2: P(186, 182)); p.addCurve(to: P(34, 46), control1: P(54, 182), control2: P(30, 124))
            p.addCurve(to: P(120, 20), control1: P(64, 46), control2: P(94, 38)); p.closeSubpath()
        }
        case .performance: return make { p in // a dome
            p.move(to: P(34, 150)); p.addCurve(to: P(120, 40), control1: P(34, 88), control2: P(72, 40))
            p.addCurve(to: P(206, 150), control1: P(168, 40), control2: P(206, 88)); p.addCurve(to: P(170, 196), control1: P(206, 178), control2: P(192, 196))
            p.addLine(to: P(70, 196)); p.addCurve(to: P(34, 150), control1: P(48, 196), control2: P(34, 178)); p.closeSubpath()
        }
        case .apps:
            var turn = CGAffineTransform(translationX: 120, y: 120).rotated(by: .pi / 4)
            return round(-74, -74, 148, 148, 30).copy(using: &turn)!
        case .clutter: return make { p in // a page with a cut corner
            p.move(to: P(62, 36)); p.addLine(to: P(152, 36)); p.addQuadCurve(to: P(165, 42), control: P(160, 36)); p.addLine(to: P(200, 74))
            p.addQuadCurve(to: P(206, 88), control: P(206, 80)); p.addLine(to: P(206, 174))
            p.addArc(tangent1End: P(206, 204), tangent2End: P(176, 204), radius: 30); p.addArc(tangent1End: P(32, 204), tangent2End: P(32, 174), radius: 30)
            p.addArc(tangent1End: P(32, 36), tangent2End: P(62, 36), radius: 30); p.closeSubpath()
        }
        case .lens: return round(24, 24, 192, 192, 54)
        case .memory: return round(36, 36, 168, 168, 34)
        }
    }

    private static func glyph(_ id: SectionID) -> [Stroke] {
        switch id {
        case .smart: return [Stroke(make { p in // a heart
            p.move(to: P(120, 160)); p.addCurve(to: P(74, 101), control1: P(92, 139), control2: P(74, 121)); p.addCurve(to: P(98, 76), control1: P(74, 86), control2: P(85, 76))
            p.addCurve(to: P(120, 89), control1: P(107, 76), control2: P(115, 81)); p.addCurve(to: P(142, 76), control1: P(125, 81), control2: P(133, 76))
            p.addCurve(to: P(166, 101), control1: P(155, 76), control2: P(166, 86)); p.addCurve(to: P(120, 160), control1: P(166, 121), control2: P(148, 139)); p.closeSubpath()
        })]
        case .cleanup: return [Stroke(make { p in // a sparkle
            p.move(to: P(120, 80))
            for (x, y) in [(166.0, 126.0), (120, 172), (74, 126), (120, 80)] { p.addQuadCurve(to: P(x, y), control: P(120 + (x == 120 ? (y > 126 ? 7 : -7) : x > 120 ? 7 : -7), 126 + (y == 126 ? (x > 120 ? -7 : 7) : y > 126 ? 7 : -7))) }
            p.closeSubpath()
        }), Stroke(circle(163, 168, 8)), Stroke(circle(82, 173, 5.5), 0.8)]
        case .protection: return [Stroke(make { p in // a keyhole
            p.move(to: P(133, 124)); p.addArc(center: P(120, 104), radius: 24, startAngle: 0.99, endAngle: .pi - 0.99, clockwise: true)
            p.addLine(to: P(100, 157)); p.addQuadCurve(to: P(105, 163), control: P(99, 163)); p.addLine(to: P(135, 163)); p.addQuadCurve(to: P(140, 157), control: P(141, 163)); p.closeSubpath()
        })]
        case .performance: return [Stroke(wide(make { $0.addArc(center: P(120, 148), radius: 48, startAngle: .pi, endAngle: 0, clockwise: false) }, 13))]
        case .apps: return [Stroke(round(80, 80, 35, 35, 10)), Stroke(round(125, 80, 35, 35, 10), 0.75), Stroke(round(80, 125, 35, 35, 10), 0.75), Stroke(circle(142.5, 142.5, 17.5))]
        case .clutter: return [Stroke(round(92, 76, 56, 14, 7), 0.55), Stroke(round(80, 98, 80, 17, 8), 0.78), Stroke(round(70, 123, 100, 42, 11))]
        case .lens: return [Stroke(make { p in // a slice lifted out of a disc
            p.move(to: P(118, 122)); p.addLine(to: P(118, 74)); p.addArc(center: P(118, 122), radius: 48, startAngle: -.pi / 2, endAngle: 0, clockwise: true); p.closeSubpath()
        }), Stroke(make { p in p.move(to: P(128, 112)); p.addLine(to: P(128, 64)); p.addArc(center: P(128, 112), radius: 48, startAngle: -.pi / 2, endAngle: 0, clockwise: false); p.closeSubpath() }, 0.72)]
        case .memory: return [Stroke(wide(round(82, 82, 76, 76, 16), 11)), Stroke(round(105, 105, 30, 30, 8))]
        }
    }
    private static var needle: CGPath {
        make { p in p.move(to: P(113, 145)); p.addLine(to: P(141, 100)); p.addLine(to: P(145, 102)); p.addLine(to: P(128, 151)); p.addArc(center: P(120, 149), radius: 8, startAngle: 0.25, endAngle: .pi + 0.5, clockwise: false); p.closeSubpath() }
    }
}
