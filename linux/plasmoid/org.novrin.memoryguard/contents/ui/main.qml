// Novrin Memory Guard: a system tray entry and an app window (`plasmawindowed org.novrin.memoryguard`,
// from org.novrin.memoryguard.desktop). The work is done by /usr/bin/novrin-memory-guard, which prints
// JSON (docs/cli.md); this file runs it only through the wrapper mg() and keeps the answers. Status is
// read when the plasmoid loads, when the popup or window opens and every 10 s while it is open; the
// tray reads `status --brief` every 30 s while the widget exists. Plasma's executable engine hands over a command's output only when it ends, so
// the check-up runs `check` and the window plays its events back one by one. Original Novrin work.
import QtQuick
import QtQuick.Layouts
import org.kde.plasma.plasmoid
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasma5support as P5Support
import org.kde.kirigami as Kirigami
import "logic.js" as Logic

PlasmoidItem {
    id: root

    property var status: ({})           // novrin-memory-guard status
    property bool statusRead: false
    property string phase: "idle"        // idle, check, done
    property var events: []              // the check's JSON lines
    property int shown: 0                // events played back so far
    property string checkSource: ""      // the running check, "" when none
    property string checkError: ""
    property var pending: ({})           // source name -> function(answer)
    property int runs: 0
    property string acting: ""           // "pause", "resume" or "close" while one runs
    property string backgroundError: ""  // the last pause/resume error sentence, "" after a success
    property var closed: ({})            // group id -> "Closed" or the error sentence
    property var logEntries: []
    property bool logRead: false
    property var tray: ({})              // the newest status --brief or status, for the tray
    property bool trayRead: false
    property var settings: ({})          // the settings command's (or status's) settings object
    property string settingsError: ""    // the last settings change's error, "" after a success
    property bool settingsBusy: false
    property int settingsGen: 0          // a status started before a settings change keeps its old settings out

    readonly property bool windowed: Plasmoid.formFactor === PlasmaCore.Types.Planar || Plasmoid.formFactor === PlasmaCore.Types.Application
    readonly property bool viewOpen: expanded || windowed
    // Reduced motion: Plasma's animation speed at its fastest makes the durations 0.
    readonly property bool reducedMotion: Kirigami.Units.longDuration <= 1
    readonly property var check: Logic.replay(events, shown)
    readonly property string level: tray.level || ""
    readonly property bool attention: Logic.needsAttention(tray)
    readonly property var pressureNow: Logic.pressure(status)

    Plasmoid.icon: "org.novrin.memoryguard"
    Plasmoid.status: attention ? PlasmaCore.Types.NeedsAttentionStatus : PlasmaCore.Types.ActiveStatus
    toolTipMainText: i18n("Memory Guard")
    toolTipSubText: !trayRead ? i18n("Reading memory…")
        : !tray.memory ? i18n("Memory could not be read.")
        : Logic.traySub(tray, status)

    switchWidth: Kirigami.Units.gridUnit * 20
    switchHeight: Kirigami.Units.gridUnit * 20
    preferredRepresentation: windowed ? fullRepresentation : compactRepresentation

    function sq(s) { return "'" + String(s).replace(/'/g, "'\\''") + "'"; }
    function run(argv, done) {
        runs += 1;
        const source = argv.map(sq).join(" ") + " #" + runs;  // unique per request
        pending[source] = done;
        shell.connectSource(source);
        return source;
    }
    // The only ways a command is run: the wrapper, and opening the window.
    function mg(args, done) { return run(["novrin-memory-guard"].concat(args), done); }
    function openWindow() { run(["plasmawindowed", "org.novrin.memoryguard"], () => {}); }

    P5Support.DataSource {
        id: shell
        engine: "executable"
        onNewData: (source, data) => {
            const done = root.pending[source];
            delete root.pending[source];
            disconnectSource(source);
            if (done) done({ code: data["exit code"], stdout: data["stdout"] || "", stderr: (data["stderr"] || "").trim() });
        }
    }
    function json(text) { try { return JSON.parse(text); } catch (e) { return null; } }
    function errorOf(answer, fallback) {
        const o = json(answer.stdout);
        return o && o.error ? o.error : (answer.stderr || fallback);
    }

    function refreshStatus() {
        const gen = settingsGen;
        mg(["status"], answer => {
            root.status = json(answer.stdout) || {};
            root.statusRead = true;
            root.tray = root.status;
            root.trayRead = true;
            if (root.status.settings && gen === root.settingsGen) root.settings = root.status.settings;
        });
    }
    function refreshBrief() {
        mg(["status", "--brief"], answer => {
            root.tray = json(answer.stdout) || {};
            root.trayRead = true;
        });
    }

    // --- Check-up ---
    // instant: no step-by-step playback, the results show at once (opening the view, 1.1.3).
    function startCheck(instant) {
        if (phase === "check") return;
        events = [];
        shown = 0;
        checkError = "";
        phase = "check";
        checkSource = mg(["check"], answer => {
            root.checkSource = "";
            root.events = Logic.parseLines(answer.stdout);
            if (root.events.length === 0) {
                root.checkError = errorOf(answer, i18n("The check-up could not run."));
                root.phase = "idle";
            } else if (root.reducedMotion || instant === true) {
                root.shown = root.events.length;  // no waits between steps; the order is kept
            }
        });
    }
    // Opening the window or the popup shows the dashboard (the check-up's results), fresh each
    // time, not the intro page; the intro stays only when the check-up cannot run (1.1.3).
    onViewOpenChanged: if (viewOpen && phase !== "check") startCheck(true)
    // Stop: the playback ends and a check still running is stopped (its source is let go, which
    // ends the process).
    function stopCheck() {
        if (checkSource !== "") {
            delete pending[checkSource];
            shell.disconnectSource(checkSource);
            checkSource = "";
        }
        phase = "idle";
        events = [];
        shown = 0;
    }
    onShownChanged: if (phase === "check" && events.length > 0 && shown >= events.length) {
        phase = "done";
        refreshStatus();
    }
    // One event every 350 ms (the contract's window pace).
    Timer {
        interval: 350
        repeat: true
        running: root.phase === "check" && root.shown < root.events.length
        onTriggered: root.shown += 1
    }

    // --- Actions from the done view ---
    function closeGroup(id) {
        if (acting !== "") return;
        acting = "close";
        mg(["close", id], answer => {
            root.acting = "";
            const c = Object.assign({}, root.closed);
            c[id] = answer.code === 0 ? i18n("Closed") : errorOf(answer, i18n("The app could not be closed."));
            root.closed = c;
            root.refreshStatus();
        });
    }
    function pauseBackground() {
        if (acting !== "") return;
        acting = "pause";
        mg(["pause"], answer => {
            root.acting = "";
            root.backgroundError = answer.code === 0 ? "" : errorOf(answer, i18n("Could not pause file indexing."));
            root.refreshStatus();
        });
    }
    function resumeBackground() {
        if (acting !== "") return;
        acting = "resume";
        mg(["resume"], answer => {
            root.acting = "";
            root.backgroundError = answer.code === 0 ? "" : errorOf(answer, i18n("Could not resume file indexing."));
            root.refreshStatus();
        });
    }
    function readLog() {
        logRead = false;
        mg(["log", "--days", "7"], answer => {
            const o = json(answer.stdout);
            root.logEntries = o && o.entries ? Logic.logRows(o.entries) : [];
            root.logRead = true;
        });
    }
    // --- Settings: each change runs one settings command and shows what it printed ---
    function settingsAnswer(answer, fallback) {
        root.settingsBusy = false;
        root.settingsGen += 1;
        const o = json(answer.stdout);
        if (answer.code === 0 && o && o.settings) {
            root.settings = o.settings;
            root.settingsError = "";
        } else {
            root.settingsError = errorOf(answer, fallback);
        }
    }
    function readSettings() {
        if (settingsBusy) return;  // a change's own answer clears busy and bumps the counter, not a read
        mg(["settings"], answer => root.settingsAnswer(answer, i18n("Could not read Memory Guard's settings.")));
    }
    function setPauseBackground(on) {
        if (settingsBusy) return;
        settingsBusy = true;
        const onOff = on ? "on" : "off";
        mg(["settings", "pause", onOff], answer => root.settingsAnswer(answer, i18n("Could not change the setting.")));
    }
    function setWarnLow(on) {
        if (settingsBusy) return;
        settingsBusy = true;
        const onOff = on ? "on" : "off";
        mg(["settings", "warn", onOff], answer => root.settingsAnswer(answer, i18n("Could not change the setting.")));
    }
    function unmute(id) {
        if (settingsBusy) return;
        settingsBusy = true;
        mg(["settings", "unmute", id], answer => root.settingsAnswer(answer, i18n("Could not unmute the app.")));
    }
    // gb: the new budget with one decimal ("4.5", Logic.budgetStep) or "off".
    function setBudget(id, gb) {
        if (settingsBusy || gb === "") return;
        settingsBusy = true;
        mg(["settings", "budget", id, gb], answer => root.settingsAnswer(answer, i18n("Could not change the budget.")));
    }
    readonly property bool anyPaused: (status.background || []).some(b => b.state === "paused")

    // Status: every 10 s while the view is open; nothing while it is closed.
    Timer {
        interval: 10 * 1000
        repeat: true
        running: root.viewOpen
        onTriggered: root.refreshStatus()
    }
    // The tray: status --brief every 30 s while the widget exists, open or not.
    Timer {
        interval: 30 * 1000
        repeat: true
        running: true
        onTriggered: root.refreshBrief()
    }
    onExpandedChanged: if (root.expanded) refreshStatus()
    Component.onCompleted: {
        refreshStatus();  // once, for the tray icon's state
        if (viewOpen) startCheck(true);  // a window (plasmawindowed) is open from the start
    }

    compactRepresentation: MouseArea {
        hoverEnabled: true
        onClicked: root.expanded = !root.expanded
        onDoubleClicked: {
            root.expanded = false;
            root.openWindow();
        }
        Accessible.name: i18n("Memory Guard")
        Kirigami.Icon {
            anchors.fill: parent
            source: "org.novrin.memoryguard"
            active: parent.containsMouse
        }
        // Attention: an amber dot when memory is tight or an app is over its budget.
        Rectangle {
            visible: root.attention
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            width: Math.max(6, Math.round(parent.width * 0.32))
            height: width
            radius: width / 2
            color: Logic.toneColor("attention")
            border.width: 1
            border.color: "#0a0e25"
        }
    }

    fullRepresentation: FullView {
        // plasmawindowed opens the window at its minimum size, so the minimum is the designed size
        // (as Novrin Shield does).
        store: root
        Layout.preferredWidth: root.windowed ? 1120 : Kirigami.Units.gridUnit * 34
        Layout.preferredHeight: root.windowed ? 680 : Kirigami.Units.gridUnit * 26
        Layout.minimumWidth: root.windowed ? 1120 : Kirigami.Units.gridUnit * 30
        Layout.minimumHeight: root.windowed ? 680 : Kirigami.Units.gridUnit * 24
    }
}
