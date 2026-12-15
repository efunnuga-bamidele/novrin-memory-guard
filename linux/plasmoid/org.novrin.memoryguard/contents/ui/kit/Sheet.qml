// Novrin app kit: a centred sheet over a scrim, inside the window. Its rows go in the default slot;
// Done closes it (also Escape or a click on the scrim). Original Novrin work.
import QtQuick
import QtQuick.Layouts
import QtQuick.Templates as T

Item {
    id: sheet
    property string title
    property int sheetWidth: 480
    default property alias content: body.data
    signal closed()
    visible: false
    function open() { visible = true; forceActiveFocus(); }
    function close() { visible = false; closed(); }
    Keys.onEscapePressed: close()

    Rectangle { anchors.fill: parent; color: Tokens.scrim }
    MouseArea { anchors.fill: parent; onClicked: sheet.close() }
    Rectangle {
        anchors.centerIn: parent
        width: Math.min(sheet.sheetWidth, sheet.width - 48)
        height: Math.min(column.implicitHeight + 48, sheet.height - 48)
        radius: 24
        border.width: 1
        border.color: Qt.rgba(1, 1, 1, 0.12)
        gradient: Gradient {
            GradientStop { position: 0; color: Tokens.sheetTop }
            GradientStop { position: 1; color: Tokens.sheetBottom }
        }
        Accessible.role: Accessible.Dialog
        Accessible.name: sheet.title
        MouseArea { anchors.fill: parent }  // clicks inside do not close it
        ColumnLayout {
            id: column
            anchors.fill: parent
            anchors.margins: 24
            spacing: 12
            Text {
                textFormat: Text.PlainText
                Layout.fillWidth: true
                text: sheet.title
                font.family: Tokens.family; font.pixelSize: 22; font.weight: Font.Bold
                color: Tokens.text
            }
            ColumnLayout { id: body; Layout.fillWidth: true; Layout.fillHeight: true; spacing: 0 }
            T.Button {
                id: done
                Layout.alignment: Qt.AlignRight
                text: "Done"
                Accessible.name: text
                implicitHeight: 40
                implicitWidth: 92
                onClicked: sheet.close()
                background: Rectangle {
                    radius: 12
                    color: Qt.rgba(1, 1, 1, done.hovered ? 0.08 : 0)
                    border.width: done.visualFocus ? 2 : 1
                    border.color: done.visualFocus ? Tokens.focus : Qt.rgba(1, 1, 1, 0.22)
                }
                contentItem: Text {
                    textFormat: Text.PlainText
                    text: done.text
                    horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                    font.family: Tokens.family; font.pixelSize: 14; font.weight: Font.DemiBold
                    color: Tokens.text
                }
            }
        }
    }
}
