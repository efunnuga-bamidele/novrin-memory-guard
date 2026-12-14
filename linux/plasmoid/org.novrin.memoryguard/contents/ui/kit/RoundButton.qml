// Novrin app kit: the round action button (104, face inset 8) with its progress ring (stroke 3.5,
// from 12 o'clock, clockwise) and halo. mode: idle, running or done. Original Novrin work.
import QtQuick
import QtQuick.Shapes
import QtQuick.Templates as T

T.AbstractButton {
    id: control
    property string mode: "idle"
    property real progress: 0
    implicitWidth: 104
    implicitHeight: 104
    hoverEnabled: true
    Accessible.name: text
    Accessible.role: Accessible.Button

    property real shownProgress: progress
    Behavior on shownProgress { NumberAnimation { duration: (control.progress === 0 ? 600 : 450) * Tokens.motion; easing.type: Easing.OutCubic } }

    background: Item {
        Glow {  // the halo, breathing
            anchors.centerIn: parent
            width: parent.width + 36; height: width
            tint: control.mode === "done" ? "#2dd4bf" : "#3554d1"
            strength: control.mode === "running" ? 0.4 : 0.7
            stop: 0.7
            SequentialAnimation on scale {
                running: Tokens.motion > 0 && control.visible
                loops: Animation.Infinite
                NumberAnimation { from: 1; to: 1.06; duration: 1800; easing.type: Easing.InOutSine }
                NumberAnimation { from: 1.06; to: 1; duration: 1800; easing.type: Easing.InOutSine }
            }
        }
        Shape {
            id: ring
            anchors.fill: parent
            preferredRendererType: Shape.CurveRenderer
            ShapePath {  // the track
                fillColor: "transparent"
                strokeColor: Qt.rgba(1, 1, 1, 0.14)
                strokeWidth: 3.5
                PathAngleArc { centerX: 52; centerY: 52; radiusX: 47; radiusY: 47; startAngle: -90; sweepAngle: 360 }
            }
            ShapePath {  // the progress
                fillColor: "transparent"
                strokeColor: "#2dd4bf"
                strokeWidth: control.shownProgress > 0 ? 3.5 : 0
                capStyle: ShapePath.RoundCap
                PathAngleArc { centerX: 52; centerY: 52; radiusX: 47; radiusY: 47; startAngle: -90; sweepAngle: 360 * Math.min(1, control.shownProgress) }
            }
        }
        Rectangle {  // the face
            anchors.fill: parent
            anchors.margins: 8
            radius: width / 2
            scale: control.pressed ? 0.95 : control.hovered ? 1.04 : 1
            Behavior on scale { NumberAnimation { duration: 250 * Tokens.motion; easing.type: Easing.OutBack } }
            rotation: -60  // the gradient runs at about 150 degrees
            gradient: Gradient {
                GradientStop { position: 0; color: control.mode === "running" ? "#26306a" : control.mode === "done" ? "#4fe3cf" : "#5a7cff" }
                GradientStop { position: 0.45; color: control.mode === "running" ? "#1e2558" : control.mode === "done" ? "#14b8a6" : "#3554d1" }
                GradientStop { position: 1; color: control.mode === "running" ? "#151b45" : control.mode === "done" ? "#0b6f78" : "#11a394" }
            }
            border.width: control.visualFocus ? 2 : 1
            border.color: control.visualFocus ? Tokens.focus : Qt.rgba(1, 1, 1, control.mode === "running" ? 0.2 : 0.4)
        }
    }
    contentItem: Item {
        Text {
            textFormat: Text.PlainText
            // Label fitting: max width 72; one long word gets smaller, words wrap to two lines.
            readonly property bool longWord: control.text.indexOf(" ") < 0 && control.text.length >= 9
            anchors.centerIn: parent
            width: 72
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            maximumLineCount: 2
            text: control.text
            color: "#ffffff"
            font.family: Tokens.family
            font.pixelSize: longWord ? 12.5 : 15
            font.weight: Font.Bold
            lineHeight: 17
            lineHeightMode: Text.FixedHeight
        }
    }
}
