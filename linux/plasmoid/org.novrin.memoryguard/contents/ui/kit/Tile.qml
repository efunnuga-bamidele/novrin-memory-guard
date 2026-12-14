// Novrin app kit: one check-up tile. phase: waiting (dimmed, "waiting…"), active (lit with its
// palette, its headline, its steps and its big emblem) or finished (result, sub, status chip and an
// optional action). Original Novrin work.
import QtQuick
import QtQuick.Layouts
import QtQuick.Templates as T

Item {
    id: tile
    property string name
    property string verb
    property var colors: ["#ffffff", "#3554d1", "#16206b"]
    property url emblem
    property string phase: "waiting"
    property var steps: []           // [{label, value}] received so far
    property bool working: true      // a step is still to come (spinner row)
    property string result
    property string sub
    property color errorColor: "#ff8a7a"
    property string error            // a failed action's sentence, shown under the result
    property string tone: "unknown"
    property color toneColor: "#94a3b8"
    property string chip
    property string actionLabel
    property bool actionEnabled: true
    property bool highlighted: false
    signal action()

    readonly property bool active: phase === "active"
    readonly property color c1: colors[0]
    readonly property color c2: colors[1]
    readonly property color c3: colors[2]
    opacity: phase === "waiting" ? 0.55 : 1
    Behavior on opacity { NumberAnimation { duration: 300 * Tokens.motion } }

    Rectangle {  // glass (waiting, finished) or the palette's fill (active)
        id: card
        anchors.fill: parent
        radius: Tokens.tileRadius
        clip: true
        gradient: Gradient {
            GradientStop { position: 0; color: tile.active ? tile.c2 : Tokens.glassTop }
            GradientStop { position: 0.55; color: tile.active ? Qt.tint(tile.c2, Qt.rgba(tile.c3.r, tile.c3.g, tile.c3.b, 0.5)) : Qt.rgba(1, 1, 1, 0.06) }
            GradientStop { position: 1; color: tile.active ? tile.c3 : Tokens.glassBottom }
        }
        border.width: tile.highlighted ? 2 : 1
        border.color: tile.highlighted ? Tokens.focus
            : tile.active ? Qt.rgba(tile.c1.r, tile.c1.g, tile.c1.b, 0.55)
            : tile.phase === "finished" && tile.tone === "attention" ? Qt.rgba(251 / 255, 191 / 255, 36 / 255, 0.38)
            : Tokens.hairline
        Glow {  // active: c1 light behind the emblem; finished: a tint of c2 from the top right
            visible: tile.phase !== "waiting"
            tint: tile.active ? tile.c1 : tile.c2
            strength: tile.active ? 0.7 : 0.45
            stop: tile.active ? 0.62 : 0.7
            width: tile.active ? card.width * 1.6 : card.width * 1.4
            height: tile.active ? card.height * 1.4 : card.height * 1.8
            x: tile.active ? card.width * 0.78 - width / 2 : card.width - width / 2
            y: tile.active ? card.height * 0.58 - height / 2 : -height / 2
        }
    }

    Image {
        id: art
        source: tile.emblem
        readonly property real size: tile.active ? Math.min(220, tile.height * 0.62, tile.width * 0.4) : 44
        width: size; height: size
        sourceSize.width: 220; sourceSize.height: 220
        x: tile.active ? tile.width - size - 28 : tile.width - size - 16
        y: (tile.active ? (tile.height - size) / 2 : 16) + floatBy
        property real floatBy: 0
        SequentialAnimation on floatBy {
            running: tile.active && Tokens.motion > 0
            loops: Animation.Infinite
            NumberAnimation { from: 0; to: -8; duration: 1600; easing.type: Easing.InOutSine }
            NumberAnimation { from: -8; to: 0; duration: 1600; easing.type: Easing.InOutSine }
        }
        opacity: tile.phase === "waiting" ? 0.45 : 1
    }

    Text {
        textFormat: Text.PlainText
        id: label
        x: 18; y: 16
        width: tile.width - 36 - (tile.active ? 0 : 52)
        text: tile.name
        elide: Text.ElideRight
        font.family: Tokens.family; font.pixelSize: 13; font.weight: Font.DemiBold
        color: tile.active || tile.phase === "finished" ? "#ffffff" : Tokens.secondary
    }

    // Active: the headline and the steps.
    ColumnLayout {
        visible: tile.active
        x: 18; y: label.y + label.height + 8
        width: Math.min(tile.width * 0.58, tile.width - art.size - 64)
        spacing: 12
        Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            text: tile.verb
            wrapMode: Text.WordWrap
            maximumLineCount: 2
            font.family: Tokens.family; font.pixelSize: tile.height < 300 ? 26 : 34; font.weight: 750
            font.letterSpacing: -0.5
            color: "#ffffff"
        }
        Rectangle {
            Layout.fillWidth: true
            implicitHeight: rows.implicitHeight + 16
            radius: 14
            color: Qt.rgba(8 / 255, 10 / 255, 40 / 255, 0.38)
            ColumnLayout {
                id: rows
                anchors.fill: parent
                anchors.margins: 8
                anchors.leftMargin: 12; anchors.rightMargin: 12
                spacing: 0
                Repeater {
                    model: tile.steps
                    delegate: RowLayout {
                        required property var modelData
                        Layout.fillWidth: true
                        Layout.preferredHeight: 34
                        spacing: 10
                        Text { textFormat: Text.PlainText; Layout.fillWidth: true; text: modelData.label; elide: Text.ElideRight; color: "#ffffff"; font.family: Tokens.family; font.pixelSize: 14 }
                        Text { textFormat: Text.PlainText; text: modelData.value; color: "#dfe4ff"; font.family: Tokens.family; font.pixelSize: 14; font.weight: Font.DemiBold }
                        Text { textFormat: Text.PlainText; Layout.preferredWidth: 18; horizontalAlignment: Text.AlignHCenter; text: "✓"; color: "#ffffff"; font.pixelSize: 15; font.weight: Font.Bold; Accessible.name: "done" }
                    }
                }
                RowLayout {  // the step being read now
                    visible: tile.working
                    Layout.fillWidth: true
                    Layout.preferredHeight: 34
                    Text { textFormat: Text.PlainText; Layout.fillWidth: true; text: "…"; color: Tokens.secondary; font.family: Tokens.family; font.pixelSize: 14 }
                    Rectangle {
                        Layout.preferredWidth: 14; Layout.preferredHeight: 14; Layout.rightMargin: 2
                        radius: 7
                        color: "transparent"
                        border.width: 2.5
                        border.color: Qt.rgba(1, 1, 1, 0.3)
                        Rectangle { width: 5; height: 5; radius: 2.5; color: "#ffffff"; x: 4.5; y: -1 }
                        RotationAnimator on rotation {
                            from: 0; to: 360; duration: 900
                            loops: Animation.Infinite
                            running: tile.working && tile.active && Tokens.motion > 0
                        }
                    }
                }
            }
        }
    }

    // Waiting or finished.
    ColumnLayout {
        visible: !tile.active
        anchors.left: parent.left; anchors.right: parent.right; anchors.bottom: parent.bottom
        anchors.margins: 18; anchors.bottomMargin: 14
        spacing: 4
        Text {
            textFormat: Text.PlainText
            visible: tile.phase === "waiting"
            text: "waiting…"
            font.family: Tokens.family; font.pixelSize: 13
            color: Tokens.tertiary
        }
        Text {
            textFormat: Text.PlainText
            visible: tile.phase === "finished"
            Layout.fillWidth: true
            text: tile.result
            elide: Text.ElideRight
            font.family: Tokens.family; font.pixelSize: 20; font.weight: Font.Bold
            color: Tokens.text
        }
        Text {
            textFormat: Text.PlainText
            visible: tile.phase === "finished" && tile.sub !== ""
            Layout.fillWidth: true
            text: tile.sub
            elide: Text.ElideRight
            font.family: Tokens.family; font.pixelSize: 12; font.weight: Font.Medium
            color: Tokens.secondary
        }
        Text {
            textFormat: Text.PlainText
            visible: tile.phase === "finished" && tile.error !== ""
            Layout.fillWidth: true
            text: tile.error
            wrapMode: Text.WordWrap
            font.family: Tokens.family; font.pixelSize: 12
            color: tile.errorColor
        }
        RowLayout {
            visible: tile.phase === "finished"
            Layout.fillWidth: true
            Layout.minimumHeight: 32
            spacing: 8
            Rectangle { width: 8; height: 8; radius: 4; color: tile.toneColor }
            Text { textFormat: Text.PlainText; text: tile.chip; font.family: Tokens.family; font.pixelSize: 13; font.weight: Font.Medium; color: "#e6e9ff" }
            Item { Layout.fillWidth: true }
            T.Button {
                id: act
                visible: tile.actionLabel !== ""
                enabled: tile.actionEnabled
                text: tile.actionLabel
                Accessible.name: text
                implicitHeight: 32
                implicitWidth: actText.implicitWidth + 28
                onClicked: tile.action()
                background: Rectangle {
                    radius: height / 2
                    color: Qt.rgba(1, 1, 1, act.hovered ? 0.16 : 0.1)
                    border.width: act.visualFocus ? 2 : 1
                    border.color: act.visualFocus ? Tokens.focus : Qt.rgba(1, 1, 1, 0.22)
                }
                contentItem: Text {
                    textFormat: Text.PlainText
                    id: actText
                    text: act.text
                    horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                    font.family: Tokens.family; font.pixelSize: 13; font.weight: Font.DemiBold
                    color: Tokens.text
                    opacity: act.enabled ? 1 : 0.5
                }
            }
        }
    }
}
