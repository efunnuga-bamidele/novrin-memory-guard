// Novrin app kit: a soft round glow, a radial gradient from a colour to nothing. Original Novrin work.
import QtQuick
import QtQuick.Shapes

Shape {
    id: glow
    property color tint
    property real strength: 0.5
    property real stop: 0.6
    preferredRendererType: Shape.CurveRenderer
    ShapePath {
        strokeWidth: -1
        fillGradient: RadialGradient {
            centerX: glow.width / 2; centerY: glow.height / 2; centerRadius: Math.max(glow.width, glow.height) / 2
            focalX: centerX; focalY: centerY
            GradientStop { position: 0; color: Qt.rgba(glow.tint.r, glow.tint.g, glow.tint.b, glow.strength) }
            GradientStop { position: glow.stop; color: Qt.rgba(glow.tint.r, glow.tint.g, glow.tint.b, 0) }
        }
        startX: 0; startY: 0
        PathLine { x: glow.width; y: 0 }
        PathLine { x: glow.width; y: glow.height }
        PathLine { x: 0; y: glow.height }
        PathLine { x: 0; y: 0 }
    }
}
