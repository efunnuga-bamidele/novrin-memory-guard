// Novrin app kit: one icon of the 64 px rail, 40x40, radius 12. The current page has a light fill
// and an accent bar at its left; the name is its tooltip and accessible name. Original Novrin work.
import QtQuick
import QtQuick.Templates as T
import org.kde.plasma.components as PC3
import org.kde.kirigami as Kirigami

T.AbstractButton {
    id: control
    property string iconName
    implicitWidth: 40
    implicitHeight: 40
    hoverEnabled: true
    Accessible.name: text
    Accessible.role: Accessible.Button
    PC3.ToolTip.text: text
    PC3.ToolTip.visible: hovered && text !== ""
    PC3.ToolTip.delay: Kirigami.Units.toolTipDelay

    background: Item {
        Rectangle {
            anchors.fill: parent
            radius: 12
            color: Qt.rgba(1, 1, 1, control.checked ? 0.10 : control.hovered ? 0.06 : 0)
            border.width: control.visualFocus ? 2 : 0
            border.color: Tokens.focus
        }
        Rectangle {  // the accent bar of the current page
            visible: control.checked
            x: -12; y: 10; width: 3; height: 20; radius: 1.5
            gradient: Gradient {
                GradientStop { position: 0; color: "#5b7cff" }
                GradientStop { position: 1; color: "#2dd4bf" }
            }
        }
    }
    contentItem: Item {
        Kirigami.Icon {
            anchors.centerIn: parent
            width: 22; height: 22
            source: control.iconName
            isMask: true
            color: control.checked ? Tokens.text : Tokens.secondary
        }
    }
}
