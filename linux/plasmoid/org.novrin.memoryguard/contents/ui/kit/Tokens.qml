// Novrin apps: the shared design tokens (colours, type, radii, motion) used by this kit.
// Original Novrin work.
pragma Singleton
import QtQuick
import org.kde.kirigami as Kirigami

QtObject {
    readonly property color text: "#eef2ff"
    readonly property color secondary: Qt.rgba(226 / 255, 232 / 255, 1, 0.76)
    readonly property color tertiary: Qt.rgba(226 / 255, 232 / 255, 1, 0.60)
    readonly property color hairline: Qt.rgba(1, 1, 1, 0.10)
    readonly property color glassTop: Qt.rgba(1, 1, 1, 0.085)
    readonly property color glassBottom: Qt.rgba(1, 1, 1, 0.035)
    readonly property color sheetTop: Qt.rgba(32 / 255, 41 / 255, 96 / 255, 0.94)
    readonly property color sheetBottom: Qt.rgba(14 / 255, 19 / 255, 48 / 255, 0.96)
    readonly property color scrim: Qt.rgba(4 / 255, 6 / 255, 18 / 255, 0.5)
    readonly property color focus: "#7dd3fc"
    readonly property color brand: "#3554d1"
    readonly property color teal: "#2dd4bf"
    readonly property string family: Qt.fontFamilies().indexOf("Inter") >= 0 ? "Inter" : Kirigami.Theme.defaultFont.family
    readonly property int tileRadius: 20
    readonly property int gap: 16
    readonly property int gutter: 24
    // Reduced motion as one flag: 0 when Plasma's animations are off, else 1.
    readonly property real motion: Kirigami.Units.longDuration <= 1 ? 0 : 1
}
