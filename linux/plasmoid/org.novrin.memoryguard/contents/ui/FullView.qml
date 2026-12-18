// The Memory Guard view: a 64 px rail and the check-up page. Idle: the emblem, what the guard does
// and a live line from status. Checking: a 3x3 grid where the active tile spans 2x2 (Logic.mgLayout).
// Done: the headline and a 3x2 grid with each tile's result and its action (Close an app…, Pause now
// or Resume, View log). The round button at the bottom runs, stops and repeats the check-up. The
// rail's gear opens Settings (the two switches, budgets and muted apps).
// Original Novrin work.
import QtQuick
import QtQuick.Layouts
import QtQuick.Templates as T
import org.kde.kirigami as Kirigami
import "kit" as Kit
import "logic.js" as Logic

Item {
    id: view
    property var store
    property int highlight: -1
    readonly property bool hasRail: width >= 700
    readonly property var check: store.check
    readonly property var layout: store.phase === "check" ? Logic.mgLayout(check.active) : Logic.doneLayout()
    readonly property var groups: store.status.groups || []
    readonly property var closable: groups.filter(g => g.closable)
    readonly property var budgetRows: Logic.budgetRows(store.status, store.settings)
    readonly property var mutedRows: Logic.mutedRows(store.status, store.settings)

    // In its own window there is no "popup opened": read the status when shown.
    Component.onCompleted: if (store.windowed) store.refreshStatus()

    function liveLine() {
        if (!store.statusRead) return i18n("Reading memory…");
        if (!store.status.guard || !store.status.guard.running) return i18n("Not watching");
        return store.pressureNow === null ? i18n("Watching") : i18n("Watching · memory pressure %1%", store.pressureNow);
    }
    function tileState(i) {
        if (store.phase === "done") return "finished";
        if (i === check.active && !check.tiles[i].result) return "active";
        return check.tiles[i].result ? "finished" : "waiting";
    }
    // The rail's other entries point at their tile on the check-up page.
    function point(i) {
        highlight = i;
        unhighlight.restart();
    }
    Timer { id: unhighlight; interval: 1500; onTriggered: view.highlight = -1 }

    Kit.Backdrop { anchors.fill: parent }

    // The rail's shade and its edge line sit behind the rail, not in it: a Column cannot lay out an
    // anchored child (1.1.3).
    Rectangle {
        visible: view.hasRail
        anchors.fill: rail
        color: Qt.rgba(4 / 255, 7 / 255, 22 / 255, 0.28)
        Rectangle { anchors.right: parent.right; width: 1; height: parent.height; color: Qt.rgba(1, 1, 1, 0.06) }
    }
    Column {  // the rail
        id: rail
        visible: view.hasRail
        width: view.hasRail ? 64 : 0
        anchors.top: parent.top; anchors.bottom: parent.bottom
        topPadding: 16
        spacing: 8
        Repeater {
            model: [
                { name: i18n("Check-up"), icon: "view-statistics-symbolic", tile: -1 },
                { name: i18n("Apps"), icon: "view-list-details-symbolic", tile: 1 },
                { name: i18n("Background work"), icon: "media-playback-pause-symbolic", tile: 2 },
                { name: i18n("History"), icon: "document-open-recent-symbolic", tile: 5 },
                { name: i18n("Settings"), icon: Qt.resolvedUrl("../images/settings.svg"), tile: -2 }
            ]
            delegate: Kit.RailButton {
                required property var modelData
                anchors.horizontalCenter: parent.horizontalCenter
                text: modelData.name
                iconName: modelData.icon
                checked: modelData.tile === -1
                onClicked: {
                    if (modelData.tile >= 0) view.point(modelData.tile);
                    else if (modelData.tile === -2) { view.store.readSettings(); settingsSheet.open(); }
                }
            }
        }
    }

    Item {  // the page
        id: page
        anchors.left: rail.right; anchors.right: parent.right
        anchors.top: parent.top; anchors.bottom: parent.bottom
        anchors.leftMargin: Kit.Tokens.gutter; anchors.rightMargin: Kit.Tokens.gutter
        anchors.topMargin: Kit.Tokens.gutter; anchors.bottomMargin: 128

        // Idle: the hero.
        RowLayout {
            visible: view.store.phase === "idle"
            anchors.centerIn: parent
            width: Math.min(parent.width, 1000)
            spacing: 56
            Image {
                Layout.preferredWidth: Math.min(280, page.height * 0.9)
                Layout.preferredHeight: Layout.preferredWidth
                source: Qt.resolvedUrl("../images/emblem.svg")
                sourceSize.width: 280; sourceSize.height: 280
                Accessible.ignored: true
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 14
                Text { textFormat: Text.PlainText; text: i18n("Memory Guard"); font.family: Kit.Tokens.family; font.pixelSize: view.width < 1000 ? 38 : 48; font.weight: 750; color: Kit.Tokens.text }
                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    text: i18n("Watches your PC's memory and steps in before it runs out, so the desktop keeps answering.")
                    wrapMode: Text.WordWrap
                    font.family: Kit.Tokens.family; font.pixelSize: 16; lineHeight: 1.4
                    color: Kit.Tokens.secondary
                }
                Repeater {
                    model: [
                        { text: i18n("Pauses background work when memory gets short"), icon: "media-playback-pause-symbolic", tint: "#2dd4bf" },
                        { text: i18n("Names the apps using the most, with a way to close one"), icon: "view-list-text-symbolic", tint: "#6cc0ff" },
                        { text: i18n("Keeps a log, so any slowdown can be explained later"), icon: "document-open-recent-symbolic", tint: "#a593ff" }
                    ]
                    delegate: RowLayout {
                        required property var modelData
                        readonly property color tint: modelData.tint
                        spacing: 12
                        Rectangle {
                            Layout.preferredWidth: 30; Layout.preferredHeight: 30; radius: 9
                            color: Qt.rgba(parent.tint.r, parent.tint.g, parent.tint.b, 0.18)
                            Kirigami.Icon { anchors.centerIn: parent; width: 16; height: 16; source: modelData.icon; isMask: true; color: modelData.tint }
                        }
                        Text { textFormat: Text.PlainText; Layout.fillWidth: true; text: modelData.text; wrapMode: Text.WordWrap; font.family: Kit.Tokens.family; font.pixelSize: 15; color: Kit.Tokens.text }
                    }
                }
                Rectangle {  // the live line from status
                    Layout.topMargin: 10
                    implicitWidth: live.implicitWidth + 40
                    implicitHeight: 34
                    radius: height / 2
                    color: Qt.rgba(1, 1, 1, 0.07)
                    Rectangle {
                        x: 14; anchors.verticalCenter: parent.verticalCenter
                        width: 8; height: 8; radius: 4
                        color: view.store.status.guard && view.store.status.guard.running ? Logic.toneColor("ok") : Logic.toneColor("unknown")
                    }
                    Text { textFormat: Text.PlainText; id: live; x: 30; anchors.verticalCenter: parent.verticalCenter; text: view.liveLine(); font.family: Kit.Tokens.family; font.pixelSize: 14; color: Qt.rgba(226 / 255, 232 / 255, 1, 0.86) }
                }
                Text {
                    textFormat: Text.PlainText
                    visible: view.store.checkError !== ""
                    Layout.fillWidth: true
                    text: view.store.checkError
                    wrapMode: Text.WordWrap
                    font.family: Kit.Tokens.family; font.pixelSize: 14
                    color: Logic.toneColor("attention")
                }
            }
        }

        Text { textFormat: Text.PlainText;  // Done: the headline
            id: headline
            visible: view.store.phase === "done"
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: view.check.done ? view.check.done.headline : ""
            wrapMode: Text.WordWrap
            font.family: Kit.Tokens.family; font.pixelSize: 26; font.weight: Font.DemiBold
            color: Kit.Tokens.text
        }

        Item {  // the grid
            id: grid
            visible: view.store.phase !== "idle"
            anchors.left: parent.left; anchors.right: parent.right; anchors.bottom: parent.bottom
            anchors.top: view.store.phase === "done" ? headline.bottom : parent.top
            anchors.topMargin: view.store.phase === "done" ? 16 : 0
            readonly property int rowsCount: view.store.phase === "check" ? 3 : 2
            readonly property real cellW: (width - 2 * Kit.Tokens.gap) / 3
            readonly property real cellH: (height - (rowsCount - 1) * Kit.Tokens.gap) / rowsCount

            Repeater {
                model: Logic.TILES
                delegate: Kit.Tile {
                    required property var modelData
                    required property int index
                    readonly property var cell: view.layout[index]
                    readonly property var info: view.check.tiles[index]
                    readonly property bool isBackground: modelData.id === "background"
                    x: cell.c * (grid.cellW + Kit.Tokens.gap)
                    y: cell.r * (grid.cellH + Kit.Tokens.gap)
                    width: cell.span * grid.cellW + (cell.span - 1) * Kit.Tokens.gap
                    height: cell.span * grid.cellH + (cell.span - 1) * Kit.Tokens.gap
                    Behavior on x { NumberAnimation { duration: 750 * Kit.Tokens.motion; easing.type: Easing.OutBack; easing.overshoot: 1.2 } }
                    Behavior on y { NumberAnimation { duration: 750 * Kit.Tokens.motion; easing.type: Easing.OutBack; easing.overshoot: 1.2 } }
                    Behavior on width { NumberAnimation { duration: 750 * Kit.Tokens.motion; easing.type: Easing.OutBack; easing.overshoot: 1.2 } }
                    Behavior on height { NumberAnimation { duration: 750 * Kit.Tokens.motion; easing.type: Easing.OutBack; easing.overshoot: 1.2 } }

                    name: modelData.name
                    verb: modelData.verb
                    colors: modelData.c
                    emblem: Qt.resolvedUrl("../images/" + modelData.id + ".svg")  // resolved here, not in kit/Tile.qml (1.1.3)
                    phase: view.tileState(index)
                    highlighted: view.highlight === index
                    steps: modelData.id === "apps" ? Logic.appSteps(info.steps, view.groups) : info.steps
                    working: !info.result
                    result: info.result ? info.result.result : ""
                    sub: info.result ? info.result.sub : ""
                    tone: info.result ? info.result.tone : "unknown"
                    toneColor: Logic.toneColor(tone)
                    chip: info.result ? info.result.chip : ""
                    error: isBackground ? view.store.backgroundError : ""
                    errorColor: Logic.toneColor("attention")
                    actionLabel: view.store.phase !== "done" ? ""
                        : modelData.id === "apps" ? i18n("Close an app…")
                        : isBackground ? (view.store.anyPaused ? i18n("Resume") : i18n("Pause now"))
                        : modelData.id === "history" ? i18n("View log") : ""
                    actionEnabled: view.store.acting === ""
                    onAction: {
                        if (modelData.id === "apps") closeSheet.open();
                        else if (isBackground && view.store.anyPaused) view.store.resumeBackground();
                        else if (isBackground) view.store.pauseBackground();
                        else if (modelData.id === "history") { view.store.readLog(); logSheet.open(); }
                    }
                }
            }
        }
    }

    Kit.RoundButton {
        anchors.horizontalCenter: page.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 12
        mode: view.store.phase === "check" ? "running" : view.store.phase === "done" ? "done" : "idle"
        text: view.store.phase === "check" ? i18n("Stop") : view.store.phase === "done" ? i18n("Check again") : i18n("Check")
        progress: view.store.phase === "check" && view.check.stepsTotal > 0 ? view.check.stepsShown / view.check.stepsTotal : 0
        onClicked: view.store.phase === "check" ? view.store.stopCheck() : view.store.startCheck()
    }

    Kit.Sheet {
        id: closeSheet
        anchors.fill: parent
        sheetWidth: 560
        title: i18n("Close an app")
        Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            Layout.bottomMargin: 8
            text: i18n("Memory Guard asks the app to quit. Browsers reopen their tabs next time; unsaved work in other apps may be lost.")
            wrapMode: Text.WordWrap
            font.family: Kit.Tokens.family; font.pixelSize: 14; lineHeight: 1.4
            color: Kit.Tokens.secondary
        }
        Text {
            textFormat: Text.PlainText
            visible: view.closable.length === 0
            text: i18n("No apps to close right now.")
            font.family: Kit.Tokens.family; font.pixelSize: 14
            color: Kit.Tokens.tertiary
        }
        Repeater {
            model: view.groups
            delegate: RowLayout {
                required property var modelData
                readonly property string outcome: view.store.closed[modelData.id] || ""
                readonly property string reason: Logic.reasonText(modelData)
                Layout.fillWidth: true
                Layout.preferredHeight: 56
                spacing: 12
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2
                    Text { textFormat: Text.PlainText; Layout.fillWidth: true; text: modelData.name; elide: Text.ElideRight; font.family: Kit.Tokens.family; font.pixelSize: 15; color: Kit.Tokens.text }
                    Text { textFormat: Text.PlainText; Layout.fillWidth: true; text: Logic.appValue(modelData); elide: Text.ElideRight; font.family: Kit.Tokens.family; font.pixelSize: 13; font.weight: Font.DemiBold; color: Kit.Tokens.secondary }
                }
                Text {
                    textFormat: Text.PlainText
                    visible: !modelData.closable && reason !== ""
                    Layout.maximumWidth: 220
                    text: reason
                    wrapMode: Text.WordWrap
                    horizontalAlignment: Text.AlignRight
                    font.family: Kit.Tokens.family; font.pixelSize: 13
                    color: Kit.Tokens.tertiary
                }
                Text {
                    textFormat: Text.PlainText
                    visible: outcome !== ""
                    Layout.maximumWidth: 200
                    text: outcome
                    wrapMode: Text.WordWrap
                    font.family: Kit.Tokens.family; font.pixelSize: 14
                    color: outcome === i18n("Closed") ? Logic.toneColor("ok") : Logic.toneColor("attention")
                }
                T.Button {
                    id: closeButton
                    visible: modelData.closable && outcome === ""
                    enabled: view.store.acting === ""
                    text: i18n("Close")
                    Accessible.name: i18n("Close %1", modelData.name)
                    implicitHeight: 36; implicitWidth: 80
                    onClicked: view.store.closeGroup(modelData.id)
                    background: Rectangle {
                        radius: 12
                        color: closeButton.hovered ? "#ffa194" : "#ff8a7a"
                        opacity: closeButton.enabled ? 1 : 0.5
                        border.width: closeButton.visualFocus ? 2 : 0
                        border.color: Kit.Tokens.focus
                    }
                    contentItem: Text {
                        textFormat: Text.PlainText
                        text: closeButton.text
                        horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                        font.family: Kit.Tokens.family; font.pixelSize: 14; font.weight: Font.DemiBold
                        color: "#2a0b10"
                    }
                }
            }
        }
    }

    Kit.Sheet {
        id: logSheet
        anchors.fill: parent
        sheetWidth: 560
        title: i18n("Memory log, last 7 days")
        ListView {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.preferredHeight: Math.min(contentHeight, 320)
            clip: true
            model: view.store.logEntries
            delegate: RowLayout {
                required property var modelData
                width: ListView.view.width
                spacing: 14
                Text {
                    textFormat: Text.PlainText
                    Layout.preferredWidth: 120
                    Layout.alignment: Qt.AlignTop
                    text: { const d = new Date(modelData.time); return isNaN(d.getTime()) ? modelData.time : d.toLocaleString(Qt.locale(), Locale.ShortFormat); }
                    font.family: Kit.Tokens.family; font.pixelSize: 14
                    color: Kit.Tokens.tertiary
                    topPadding: 6; bottomPadding: 6
                }
                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    text: modelData.what
                    wrapMode: Text.WordWrap
                    font.family: Kit.Tokens.family; font.pixelSize: 14
                    color: Kit.Tokens.text
                    topPadding: 6; bottomPadding: 6
                }
            }
        }
        Text {
            textFormat: Text.PlainText
            visible: view.store.logRead && view.store.logEntries.length === 0
            text: i18n("Nothing happened in the last 7 days.")
            font.family: Kit.Tokens.family; font.pixelSize: 14
            color: Kit.Tokens.secondary
        }
        Text {
            textFormat: Text.PlainText
            Layout.topMargin: 8
            text: i18n("Kept in ~/.local/state/novrin-memory-guard, up to 20 MB.")
            font.family: Kit.Tokens.family; font.pixelSize: 13
            color: Kit.Tokens.tertiary
        }
    }

    // A quiet outlined button for the settings rows (-, +, Remove, Unmute).
    component SoftButton: T.Button {
        id: soft
        implicitHeight: 32
        implicitWidth: Math.max(36, softLabel.implicitWidth + 24)
        Accessible.name: text
        background: Rectangle {
            radius: 10
            color: Qt.rgba(1, 1, 1, soft.hovered && soft.enabled ? 0.10 : 0.05)
            opacity: soft.enabled ? 1 : 0.4
            border.width: soft.visualFocus ? 2 : 1
            border.color: soft.visualFocus ? Kit.Tokens.focus : Qt.rgba(1, 1, 1, 0.18)
        }
        contentItem: Text {
            id: softLabel
            textFormat: Text.PlainText
            text: soft.text
            opacity: soft.enabled ? 1 : 0.5
            horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
            font.family: Kit.Tokens.family; font.pixelSize: 14; font.weight: Font.DemiBold
            color: Kit.Tokens.text
        }
    }
    // A switch row: the label, then a teal switch. It shows the settings as last printed; a click
    // asks the command (checkable: false, so the binding stays).
    component SwitchRow: T.Switch {
        id: sw
        Layout.fillWidth: true
        checkable: false
        Accessible.name: text
        implicitHeight: Math.max(40, swLabel.implicitHeight + 12)
        indicator: Rectangle {
            x: sw.width - width; anchors.verticalCenter: parent.verticalCenter
            width: 44; height: 24; radius: 12
            opacity: sw.enabled ? 1 : 0.5
            color: sw.checked ? Kit.Tokens.teal : Qt.rgba(1, 1, 1, 0.16)
            border.width: sw.visualFocus ? 2 : 0
            border.color: Kit.Tokens.focus
            Rectangle {
                x: sw.checked ? parent.width - width - 3 : 3; anchors.verticalCenter: parent.verticalCenter
                width: 18; height: 18; radius: 9
                color: "#ffffff"
                Behavior on x { NumberAnimation { duration: 150 * Kit.Tokens.motion } }
            }
        }
        contentItem: Text {
            id: swLabel
            textFormat: Text.PlainText
            text: sw.text
            rightPadding: 60
            wrapMode: Text.WordWrap
            verticalAlignment: Text.AlignVCenter
            font.family: Kit.Tokens.family; font.pixelSize: 15
            color: Kit.Tokens.text
        }
    }

    Kit.Sheet {
        id: settingsSheet
        anchors.fill: parent
        sheetWidth: 600
        title: i18n("Settings")
        Flickable {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.preferredHeight: Math.min(contentHeight, 440)
            contentHeight: settingsColumn.implicitHeight
            clip: true
            ColumnLayout {
                id: settingsColumn
                width: parent.width
                spacing: 6
                SwitchRow {
                    text: i18n("Pause background work when memory gets short")
                    checked: view.store.settings.pauseBackground !== false
                    enabled: !view.store.settingsBusy
                    onClicked: view.store.setPauseBackground(!checked)
                }
                SwitchRow {
                    text: i18n("Warn me when memory is nearly full")
                    checked: view.store.settings.warnLow !== false
                    enabled: !view.store.settingsBusy
                    onClicked: view.store.setWarnLow(!checked)
                }

                Text { textFormat: Text.PlainText; Layout.topMargin: 14; text: i18n("Budgets"); font.family: Kit.Tokens.family; font.pixelSize: 17; font.weight: Font.DemiBold; color: Kit.Tokens.text }
                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    text: i18n("Memory Guard tells you when an app uses more than its budget. It never closes the app for it.")
                    wrapMode: Text.WordWrap
                    font.family: Kit.Tokens.family; font.pixelSize: 13; lineHeight: 1.3
                    color: Kit.Tokens.secondary
                }
                Text {
                    textFormat: Text.PlainText
                    visible: view.budgetRows.length === 0
                    text: i18n("No apps to show right now.")
                    font.family: Kit.Tokens.family; font.pixelSize: 14
                    color: Kit.Tokens.tertiary
                }
                Repeater {
                    model: view.budgetRows
                    delegate: RowLayout {
                        required property var modelData
                        readonly property bool allowed: Logic.settingsId(modelData.id)
                        readonly property string lower: Logic.budgetStep(modelData.budget, modelData.bytes, -1)
                        readonly property string raise: Logic.budgetStep(modelData.budget, modelData.bytes, 1)
                        Layout.fillWidth: true
                        Layout.preferredHeight: 52
                        spacing: 8
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 2
                            Text { textFormat: Text.PlainText; Layout.fillWidth: true; text: modelData.name; elide: Text.ElideRight; font.family: Kit.Tokens.family; font.pixelSize: 15; color: Kit.Tokens.text }
                            Text { textFormat: Text.PlainText; Layout.fillWidth: true; text: Logic.budgetLine(modelData); elide: Text.ElideRight; font.family: Kit.Tokens.family; font.pixelSize: 13; color: Kit.Tokens.secondary }
                        }
                        Text {
                            textFormat: Text.PlainText
                            visible: !allowed
                            text: i18n("Budgets aren't available for this app.")
                            font.family: Kit.Tokens.family; font.pixelSize: 13
                            color: Kit.Tokens.tertiary
                        }
                        SoftButton {
                            visible: allowed
                            text: "−"
                            Accessible.name: i18n("Lower the budget for %1", modelData.name)
                            enabled: !view.store.settingsBusy && lower !== ""
                            onClicked: view.store.setBudget(modelData.id, lower)
                        }
                        SoftButton {
                            visible: allowed
                            text: "+"
                            Accessible.name: i18n("Raise the budget for %1", modelData.name)
                            enabled: !view.store.settingsBusy && raise !== ""
                            onClicked: view.store.setBudget(modelData.id, raise)
                        }
                        SoftButton {
                            text: i18n("Remove")
                            Accessible.name: i18n("Remove the budget for %1", modelData.name)
                            visible: allowed && modelData.budget !== null
                            enabled: !view.store.settingsBusy
                            onClicked: view.store.setBudget(modelData.id, "off")
                        }
                    }
                }

                Text { textFormat: Text.PlainText; Layout.topMargin: 14; text: i18n("Muted"); font.family: Kit.Tokens.family; font.pixelSize: 17; font.weight: Font.DemiBold; color: Kit.Tokens.text }
                Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    text: i18n("No growing-app or budget warnings for these apps.")
                    wrapMode: Text.WordWrap
                    font.family: Kit.Tokens.family; font.pixelSize: 13
                    color: Kit.Tokens.secondary
                }
                Text {
                    textFormat: Text.PlainText
                    visible: view.mutedRows.length === 0
                    text: i18n("No muted apps.")
                    font.family: Kit.Tokens.family; font.pixelSize: 14
                    color: Kit.Tokens.tertiary
                }
                Repeater {
                    model: view.mutedRows
                    delegate: RowLayout {
                        required property var modelData
                        Layout.fillWidth: true
                        Layout.preferredHeight: 44
                        spacing: 8
                        Text { textFormat: Text.PlainText; Layout.fillWidth: true; text: modelData.name; elide: Text.ElideRight; font.family: Kit.Tokens.family; font.pixelSize: 15; color: Kit.Tokens.text }
                        SoftButton {
                            text: i18n("Unmute")
                            visible: Logic.settingsId(modelData.id)
                            Accessible.name: i18n("Unmute %1", modelData.name)
                            enabled: !view.store.settingsBusy
                            onClicked: view.store.unmute(modelData.id)
                        }
                    }
                }
            }
        }
        Text {  // a failed change, the way the Background tile shows its error
            textFormat: Text.PlainText
            visible: view.store.settingsError !== ""
            Layout.fillWidth: true
            Layout.topMargin: 8
            text: view.store.settingsError
            wrapMode: Text.WordWrap
            font.family: Kit.Tokens.family; font.pixelSize: 14
            color: Logic.toneColor("attention")
        }
    }
}
