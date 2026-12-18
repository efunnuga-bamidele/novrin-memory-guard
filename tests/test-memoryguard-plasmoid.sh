#!/usr/bin/env bash
# Static checks for the Memory Guard plasmoid (org.novrin.memoryguard): its metadata, the only
# commands it runs, the tiles and their placement (mgLayout parity with the approved mockup), the
# check-up playback against the fake CLI, polling only while open, the Close dialog's honest text,
# the banned words, reduced motion and its desktop entry. qmllint when present.
# Usage: bash tests/test-memoryguard-plasmoid.sh
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
RUNTIME="${HERE}/../linux"
PLASMOID="${RUNTIME}/plasmoid/org.novrin.memoryguard"
UI="${PLASMOID}/contents/ui"
DESKTOP="${RUNTIME}/applications/org.novrin.memoryguard.desktop"
FAKE="${HERE}/fixtures/fake-novrin-memory-guard"
pass=0; fail=0
result() {  # result DESCRIPTION STATUS
    if [[ "$2" -eq 0 ]]; then echo "ok   $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi
}
# node: evaluate contents/ui/logic.js (a QML .pragma library) and run the body on stdin with it as L;
# the extra arguments are in args.
LOGIC_HEAD='const src = require("fs").readFileSync(process.argv[1], "utf8").replace(/^\.pragma library$/m, "");
const L = new Function(src + "; return { TILES, TONES, toneColor, mgLayout, doneLayout, parseLines, replay, gb, pressure, logRows, needsAttention, pressureWord, nameOf, traySub, appValue, reasonText, appSteps, settingsId, budgetStep, budgetRows, budgetLine, mutedRows };")();
const args = process.argv.slice(2);'
logic() { node -e "${LOGIC_HEAD}
$(cat)" "${UI}/logic.js" "$@"; }

python3 - "${PLASMOID}/metadata.json" <<'PY'
import json, sys
m = json.load(open(sys.argv[1], encoding="utf-8"))
k = m["KPlugin"]
ok = (k["Id"] == "org.novrin.memoryguard" and k["Name"] == "Memory Guard" and k["Icon"] == "org.novrin.memoryguard"
      and k["License"] == "MIT" and k["Authors"] == [{"Name": "Novrin project"}]
      and m.get("X-Plasma-NotificationArea") == "true" and m.get("KPackageStructure") == "Plasma/Applet")
sys.exit(0 if ok else 1)
PY
result "metadata: id org.novrin.memoryguard, Memory Guard, a system tray entry with the app's icon, MIT" $?

# Commands: run() is called only by mg(), which prefixes exactly novrin-memory-guard, and by
# openWindow(), which runs exactly plasmawindowed org.novrin.memoryguard; every mg() call is one of
# the contract's command lines (ID: a group id).
python3 - "${UI}" <<'PY'
import pathlib, re, sys
ALLOWED = {("status",), ("status", "--brief"), ("check",), ("close", "ID"), ("pause",), ("resume",), ("log", "--days", "7"),
           ("settings",), ("settings", "pause", "ONOFF"), ("settings", "warn", "ONOFF"), ("settings", "unmute", "ID"),
           ("settings", "budget", "ID", "GB")}
NAMES = {"id": "ID", "onOff": "ONOFF", "gb": "GB"}
src = "\n".join(f.read_text(encoding="utf-8") for f in sorted(pathlib.Path(sys.argv[1]).rglob("*.qml")))
bad = []
for line in ('function mg(args, done) { return run(["novrin-memory-guard"].concat(args), done); }',
             'function openWindow() { run(["plasmawindowed", "org.novrin.memoryguard"], () => {}); }'):
    if line not in src: bad.append("wrapper changed: " + line)
if len(re.findall(r"(?<!function )\brun\(", src)) != 2: bad.append("run( used outside mg() and openWindow()")
if len(re.findall(r"\bconnectSource\(", src)) != 1: bad.append("connectSource used outside run()")
seen = set()
for m in re.finditer(r"\bmg\(\[([^\]]*)\]", src):
    args = tuple(NAMES.get(a.strip(), a.strip().strip('"')) for a in m.group(1).split(","))
    seen.add(args)
    if args not in ALLOWED: bad.append(f"mg{args}")
if seen != ALLOWED: bad.append(f"not every command is used: {sorted(ALLOWED - seen)}")
if re.search(r"\bmg\((?!\[|args|\))", src): bad.append("mg called without a literal list")
for b in bad: print("   ", b)
sys.exit(0 if not bad else 1)
PY
result "commands: only novrin-memory-guard status [--brief], check, close ID, pause, resume, log --days 7, settings [pause|warn on/off, unmute ID, budget ID GB|off] and plasmawindowed org.novrin.memoryguard" $?

# Stop: the running check's source is let go (the engine then ends the process), and only there
# and in the engine's own answer handler.
python3 - "${UI}/main.qml" <<'PY'
import re, sys
src = open(sys.argv[1], encoding="utf-8").read()
stop = re.search(r"function stopCheck\(\) \{(.*?)\n    \}", src, re.S)
ok = bool(stop) and "shell.disconnectSource(checkSource)" in stop.group(1) and "delete pending[checkSource]" in stop.group(1)
ok &= len(re.findall(r"disconnectSource\(", src)) == 2 and 'checkSource = mg(["check"]' in src
sys.exit(0 if ok else 1)
PY
result "Stop cancels the running check (lets go of its source) and ends the playback" $?

logic <<'JS'
const want = [["memory","Memory"],["apps","Top apps"],["background","Background work"],["swap","Swap"],["safety","Safety net"],["history","History"]];
const got = L.TILES.map(t => [t.id, t.name]);
const ok = JSON.stringify(got) === JSON.stringify(want) && L.TILES.every(t => t.c.length === 3 && t.verb.endsWith("…"));
if (!ok) console.log("    " + JSON.stringify(got));
process.exit(ok ? 0 : 1);
JS
result "tiles: Memory, Top apps, Background work, Swap, Safety net, History, in the CLI's order" $?

# mgLayout parity: the cells of mgLayout() in the approved mockup (Main.dc.html), as CSS grid areas
# "row / col / span", for active = 0..5.
logic <<'JS'
const MOCKUP = {
  0: ["1 / 1 / span 2 / span 2", "1 / 3 / span 1 / span 1", "2 / 3 / span 1 / span 1", "3 / 1 / span 1 / span 1", "3 / 2 / span 1 / span 1", "3 / 3 / span 1 / span 1"],
  1: ["1 / 1 / span 1 / span 1", "1 / 2 / span 2 / span 2", "2 / 1 / span 1 / span 1", "3 / 1 / span 1 / span 1", "3 / 2 / span 1 / span 1", "3 / 3 / span 1 / span 1"],
  2: ["1 / 3 / span 1 / span 1", "2 / 3 / span 1 / span 1", "1 / 1 / span 2 / span 2", "3 / 1 / span 1 / span 1", "3 / 2 / span 1 / span 1", "3 / 3 / span 1 / span 1"],
  3: ["1 / 1 / span 1 / span 1", "1 / 2 / span 1 / span 1", "1 / 3 / span 1 / span 1", "2 / 2 / span 2 / span 2", "2 / 1 / span 1 / span 1", "3 / 1 / span 1 / span 1"],
  4: ["1 / 1 / span 1 / span 1", "1 / 2 / span 1 / span 1", "1 / 3 / span 1 / span 1", "2 / 3 / span 1 / span 1", "2 / 1 / span 2 / span 2", "3 / 3 / span 1 / span 1"],
  5: ["1 / 1 / span 1 / span 1", "1 / 2 / span 1 / span 1", "1 / 3 / span 1 / span 1", "2 / 1 / span 1 / span 1", "3 / 1 / span 1 / span 1", "2 / 2 / span 2 / span 2"]
};
let bad = 0;
for (let a = 0; a < 6; a++) {
  const got = L.mgLayout(a).map(x => `${x.r + 1} / ${x.c + 1} / span ${x.span} / span ${x.span}`);
  if (JSON.stringify(got) !== JSON.stringify(MOCKUP[a])) { bad++; console.log(`    active ${a}: ${JSON.stringify(got)}`); }
}
process.exit(bad ? 1 : 0);
JS
result "mgLayout: the active tile spans 2x2 and the others take the same cells as the mockup, active 0 to 5" $?

logic <<'JS'
const got = L.doneLayout().map(x => [x.r, x.c, x.span]);
process.exit(JSON.stringify(got) === JSON.stringify([[0,0,1],[0,1,1],[0,2,1],[1,0,1],[1,1,1],[1,2,1]]) ? 0 : 1);
JS
result "done layout: 3 columns by 2 rows in reading order" $?

# Playback of the fake CLI's check: progress counts steps, the active tile is the first without a
# result, and the end has every result and the headline.
logic "${FAKE}" <<'JS'
const ev = L.parseLines(require("child_process").execFileSync(args[0], ["check"]).toString() + "\nnot json\n");
const total = ev.filter(e => e.event === "step").length;
const first = L.replay(ev, 0), mid = L.replay(ev, 7), end = L.replay(ev, ev.length);
const bad = [];
if (first.active !== 0 || first.stepsShown !== 0 || first.stepsTotal !== total) bad.push("start");
if (mid.active !== 1 || mid.stepsShown !== 5 || mid.tiles[0].result.chip !== "Healthy" || mid.tiles[1].steps.length !== 1) bad.push("middle");
if (end.stepsShown !== total || end.tiles.some(t => !t.result) || !end.done || end.done.headline !== "Memory is tight. Closing one app would help.") bad.push("end");
if (end.tiles[5].result.tone !== "attention" || L.toneColor(end.tiles[5].result.tone) !== "#fbbf24") bad.push("tone");
bad.forEach(b => console.log("    " + b));
process.exit(bad.length ? 1 : 0);
JS
result "check-up playback: steps, active tile, results and headline from the fake CLI's check" $?

logic <<'JS'
const ok = L.toneColor("ok") === "#2dd4bf" && L.toneColor("attention") === "#fbbf24" && L.toneColor("unknown") === "#94a3b8"
  && L.toneColor("bad") === "#94a3b8" && Object.keys(L.TONES).join() === "ok,attention,unknown";
process.exit(ok ? 0 : 1);
JS
result "result colours: ok teal, attention amber, unknown grey; no red for check results" $?

logic "${FAKE}" <<'JS'
const st = JSON.parse(require("child_process").execFileSync(args[0], ["status"]).toString());
const log = JSON.parse(require("child_process").execFileSync(args[0], ["log", "--days", "7"]).toString());
const rows = L.logRows(log.entries);
const ok = L.pressure(st) === 4 && L.gb(st.memory.available) === "3.4 GB" && rows.length === 3
  && rows[0].what === "Resumed file indexing. Memory pressure 2%." && rows[2].what.startsWith("Memory got tight");
process.exit(ok ? 0 : 1);
JS
result "status and log: pressure, sizes and the log's plain sentences (snapshots left out)" $?

# Polling: one 10 s status timer that runs only while the view is open; a refresh when it opens.
python3 - "${UI}/main.qml" <<'PY'
import re, sys
src = open(sys.argv[1], encoding="utf-8").read()
timers = re.findall(r"Timer \{(.*?)\n    \}", src, re.S)
status = [t for t in timers if "refreshStatus" in t]
ok = (len(status) == 1 and "10 * 1000" in status[0] and "running: root.viewOpen" in status[0]
      and "readonly property bool viewOpen: expanded || windowed" in src
      and "onExpandedChanged: if (root.expanded) refreshStatus()" in src
      and len(re.findall(r"refreshStatus\(\)", src)) >= 3)
sys.exit(0 if ok else 1)
PY
result "polling: status every 10 s while open, nothing while closed" $?

# Close an app: only from the dialog, only closable groups, with the agreed text.
python3 - "${UI}" <<'PY'
import pathlib, re, sys
ui = pathlib.Path(sys.argv[1])
full = (ui / "FullView.qml").read_text(encoding="utf-8")
main = (ui / "main.qml").read_text(encoding="utf-8")
ok = "Memory Guard asks the app to quit. Browsers reopen their tabs next time; unsaved work in other apps may be lost." in full
ok &= "readonly property var groups: store.status.groups || []" in full
sheet = full[full.index("id: closeSheet"):full.index("id: logSheet")]
ok &= full.count("closeGroup(") == 1 and "view.store.closeGroup(modelData.id)" in sheet and "model: view.groups" in sheet
ok &= "visible: modelData.closable && outcome === \"\"" in sheet and "text: reason" in sheet and "Logic.reasonText(modelData)" in sheet
ok &= re.search(r'function closeGroup\(id\) \{.*?mg\(\["close", id\]', main, re.S) is not None and 'i18n("Closed")' in main
sys.exit(0 if ok else 1)
PY
result "Close an app: every top group with the honest text; Close (closable only) runs close ID and shows Closed or the error; the others show their reason" $?

grep -qF 'i18n("Pause now")' "${UI}/FullView.qml" && grep -qF 'i18n("Resume")' "${UI}/FullView.qml" \
    && grep -qF 'view.store.pauseBackground()' "${UI}/FullView.qml" && grep -qF 'view.store.resumeBackground()' "${UI}/FullView.qml"
result "Background work: Pause now or Resume, by whether anything is paused" $?
grep -qF 'i18n("Kept in ~/.local/state/novrin-memory-guard, up to 20 MB.")' "${UI}/FullView.qml" \
    && grep -qF 'i18n("View log")' "${UI}/FullView.qml" && grep -qF 'i18n("Memory log, last 7 days")' "${UI}/FullView.qml"
result "History: View log opens the last 7 days with where the log is kept" $?

# Wording: none of the banned words in anything the person reads or hears, and nothing borrowed
# from cleaner apps.
python3 - "${PLASMOID}" "${DESKTOP}" <<'PY'
import pathlib, re, sys
files = [p for p in pathlib.Path(sys.argv[1]).rglob("*") if p.suffix in (".qml", ".js", ".json")] + [pathlib.Path(sys.argv[2])]
BANNED = r"\b(virus|malware|threats?|protected|protection|safe|secure|anonymous|junk|boost|speed up)\b"
bad = []
for p in files:
    for n, line in enumerate(p.read_text(encoding="utf-8").splitlines(), 1):
        code = line.split("//")[0] if p.suffix in (".qml", ".js") else line
        for s in re.findall(r'"([^"]*)"', code) + ([code] if p.suffix == ".desktop" else []):
            if re.search(BANNED, s, re.I): bad.append(f"{p.name}:{n}: {s}")
for b in bad: print("   ", b)
sys.exit(0 if not bad else 1)
PY
result "wording: no virus, malware, threat, protected, protection, safe, secure, anonymous, junk or boost" $?

# Accessibility: every rail button and action has a name.
python3 - "${UI}" <<'PY'
import pathlib, re, sys
ui = pathlib.Path(sys.argv[1])
full = (ui / "FullView.qml").read_text(encoding="utf-8")
ok = all("Accessible.name: text" in (ui / "kit" / f).read_text(encoding="utf-8") for f in ("RailButton.qml", "RoundButton.qml"))
names = re.findall(r'\{ name: i18n\("([^"]+)"\), icon:', full)
ok &= names == ["Check-up", "Apps", "Background work", "History", "Settings"] and "text: modelData.name" in full
ok &= "Accessible.name: i18n(\"Close %1\", modelData.name)" in full
sys.exit(0 if ok else 1)
PY
result "accessibility: rail buttons Check-up, Apps, Background work, History, Settings and every button have names" $?

# Reduced motion: one flag; spinner, float and breathing stop, the playback skips its waits.
grep -qF 'readonly property real motion: Kirigami.Units.longDuration <= 1 ? 0 : 1' "${UI}/kit/Tokens.qml" \
    && grep -qF 'running: tile.working && tile.active && Tokens.motion > 0' "${UI}/kit/Tile.qml" \
    && grep -qF 'running: tile.active && Tokens.motion > 0' "${UI}/kit/Tile.qml" \
    && grep -qF 'running: Tokens.motion > 0 && control.visible' "${UI}/kit/RoundButton.qml" \
    && grep -qF 'root.shown = root.events.length;' "${UI}/main.qml" \
    && ! grep -nE 'duration: [0-9]+$' "${UI}/FullView.qml"
result "reduced motion: no spinner rotation, float or breathing; no waits between steps" $?

# The emblems: six tile emblems and the hero, valid SVG on the 120 grid.
python3 - "${PLASMOID}/contents/images" <<'PY'
import sys, pathlib, xml.etree.ElementTree as ET
d = pathlib.Path(sys.argv[1])
ok = True
for n in ("memory", "apps", "background", "swap", "safety", "history", "emblem"):
    root = ET.parse(d / f"{n}.svg").getroot()
    ok &= root.tag.endswith("svg") and root.get("viewBox") == "0 0 120 120"
sys.exit(0 if ok else 1)
PY
result "emblems: memory, apps, background, swap, safety, history and the hero as SVG" $?

ok=0
if grep -qiE 'clipPath|clip-path|mask|filter' "${PLASMOID}"/contents/images/*; then ok=1; fi
result "emblems: no clipPath, clip-path, mask or filter (QtSvg ignores them)" "${ok}"

python3 - "${UI}/kit" <<'PY'
import pathlib, sys
kit = pathlib.Path(sys.argv[1])
listed = {l.split()[-1] for l in (kit / "qmldir").read_text().splitlines() if l.strip()}
sys.exit(0 if listed == {p.name for p in kit.glob("*.qml")} else 1)
PY
result "kit: qmldir lists every kit component (Tokens as a singleton)" $?

grep -qF 'Layout.preferredWidth: root.windowed ? 1120' "${UI}/main.qml" && grep -qF 'Layout.minimumWidth: root.windowed ? 1120' "${UI}/main.qml" \
    && grep -qF 'readonly property bool windowed: Plasmoid.formFactor === PlasmaCore.Types.Planar || Plasmoid.formFactor === PlasmaCore.Types.Application' "${UI}/main.qml" \
    && ! grep -qE 'Plasmoid\.title|^\s*title:' "${UI}/main.qml"
result "window: 1120 by 680 and no smaller (plasmawindowed opens at the minimum), the full view in a plasmawindowed window, title left to the plasmoid's name" $?

# Tray (1.1.0): one attention condition drives both the amber dot and NeedsAttentionStatus.
grep -qF 'readonly property bool attention: Logic.needsAttention(tray)' "${UI}/main.qml" \
    && grep -qF 'Plasmoid.status: attention ? PlasmaCore.Types.NeedsAttentionStatus : PlasmaCore.Types.ActiveStatus' "${UI}/main.qml" \
    && grep -qF 'visible: root.attention' "${UI}/main.qml" \
    && grep -qF 'color: Logic.toneColor("attention")' "${UI}/main.qml" \
    && grep -qF 'toolTipMainText: i18n("Memory Guard")' "${UI}/main.qml" \
    && grep -qF ': Logic.traySub(tray, status)' "${UI}/main.qml"
result "tray: the amber dot and NeedsAttentionStatus share needsAttention(tray); the tooltip is traySub" $?

logic <<'JS'
const cases = [[{ level: "ok", overBudget: [] }, false], [{ level: "ok" }, false], [{ level: "mild", overBudget: [] }, true],
  [{ level: "high" }, true], [{ level: "ok", overBudget: ["claude"] }, true], [{}, false], [null, false]];
const bad = cases.filter(([s, want]) => L.needsAttention(s) !== want);
bad.forEach(b => console.log("    " + JSON.stringify(b)));
process.exit(bad.length ? 1 : 0);
JS
result "tray attention: level mild or high, or anything over budget; not when ok and nothing over" $?

logic "${FAKE}" <<'JS'
const run = a => JSON.parse(require("child_process").execFileSync(args[0], a).toString());
const brief = run(["status", "--brief"]), st = run(["status"]);
const bad = [];
if (Object.keys(brief).sort().join() !== "guard,level,memory,overBudget,pressure,time,version") bad.push("brief keys " + Object.keys(brief));
let t = L.traySub(brief, st);
if (t !== "3.4 GB free · pressure low · Claude over budget") bad.push(t);
t = L.traySub(Object.assign({}, brief, { level: "mild", overBudget: [] }), st);
if (t !== "3.4 GB free · pressure rising") bad.push(t);
t = L.traySub(Object.assign({}, brief, { level: "high", overBudget: ["gone.app"] }), {});
if (t !== "3.4 GB free · pressure high · gone.app over budget") bad.push(t);
bad.forEach(b => console.log("    " + b));
process.exit(bad.length ? 1 : 0);
JS
result "tray tooltip: \"<x.x> GB free · pressure low|rising|high\" plus the first app over budget (brief from the fake CLI)" $?

# The tray reads status --brief every 30 s for as long as the widget exists (also while closed).
python3 - "${UI}/main.qml" <<'PY2'
import re, sys
src = open(sys.argv[1], encoding="utf-8").read()
timers = re.findall(r"Timer \{(.*?)\n    \}", src, re.S)
brief = [t for t in timers if "refreshBrief" in t]
fn = re.search(r"function refreshBrief\(\) \{(.*?)\n    \}", src, re.S)
ok = (len(brief) == 1 and "interval: 30 * 1000" in brief[0] and "running: true" in brief[0]
      and "viewOpen" not in brief[0] and "expanded" not in brief[0]
      and bool(fn) and 'mg(["status", "--brief"]' in fn.group(1) and "root.tray =" in fn.group(1))
sys.exit(0 if ok else 1)
PY2
result "tray polling: status --brief every 30 s while the widget exists, open or closed" $?

ok=0
for want in 'Name=Memory Guard' 'GenericName=Memory watchdog' 'Exec=plasmawindowed org.novrin.memoryguard' 'Icon=org.novrin.memoryguard' 'Categories=System;Monitor;' 'Type=Application'; do
    grep -qxF "${want}" "${DESKTOP}" || { echo "    missing ${want}"; ok=1; }
done
result "desktop entry: Memory Guard, Memory watchdog, opens plasmawindowed org.novrin.memoryguard" "${ok}"

ok=0
if grep -qE 'on[A-Za-z]+Changed: *(\{ *)?if \(expanded\)' "${UI}/main.qml"; then ok=1; fi
result "onExpandedChanged reads root.expanded, not a bare expanded" "${ok}"

# GB is 2^30 bytes with one decimal (docs/cli.md).
out="$(logic <<'JS'
console.log(L.gb(4100000000) + "|" + L.gb(1073741824));
JS
)"
ok=0
[[ "${out}" == "3.8 GB|1.0 GB" ]] || ok=1
result "gb(): a GB is 2^30 bytes, one decimal (4100000000 -> 3.8 GB)" "${ok}"

python3 - "${UI}/main.qml" <<'PY'
import re, sys
src = open(sys.argv[1], encoding="utf-8").read()
bad = []
for verb in ("pause", "resume"):
    m = re.search(r'mg\(\["%s"\], answer => \{(.*?)\}\);' % verb, src, re.S)
    if not m or "errorOf(answer" not in m.group(1) or "backgroundError" not in m.group(1): bad.append(verb)
sys.exit(0 if not bad else 1)
PY
result "pause and resume keep the command's error (errorOf into backgroundError)" $?

grep -q 'error: isBackground ? view.store.backgroundError' "${UI}/FullView.qml"
result "the Background tile shows backgroundError" $?

# Text from the CLI's JSON (app names, log sentences, errors) must not render markup: every Text
# item says textFormat: Text.PlainText.
python3 - "${UI}" <<'PY'
import pathlib, re, sys
bad = []
for f in sorted(pathlib.Path(sys.argv[1]).rglob("*.qml")):
    s = f.read_text(encoding="utf-8")
    for m in re.finditer(r"(?<![.\w])Text \{", s):
        i, depth = m.end(), 1
        while depth:
            depth += {"{": 1, "}": -1}.get(s[i], 0); i += 1
        if "textFormat: Text.PlainText" not in s[m.end():i]:
            bad.append(f"{f.name}:{s.count(chr(10), 0, m.start()) + 1}")
for b in bad: print("   ", b)
sys.exit(0 if not bad else 1)
PY
result "every Text item is PlainText" $?

# 1.1.0 top apps: size, budget and growth; the reason instead of Close.
logic "${FAKE}" <<'JS'
const st = JSON.parse(require("child_process").execFileSync(args[0], ["status"]).toString());
const by = id => st.groups.find(g => g.id === id), G = 2 ** 30, bad = [];
const want = [[{ bytes: 4.1 * G, grew: 2.1 * G, budget: null }, "4.1 GB · +2.1 GB in 30 min"],
  [{ bytes: 4.6 * G, grew: 0.4 * G, budget: 4 * G }, "4.6 of 4.0 GB budget"],
  [{ bytes: 4.6 * G, grew: 0.5 * G, budget: 4 * G }, "4.6 of 4.0 GB budget · +0.5 GB in 30 min"],
  [{ bytes: 4.1 * G, grew: -1 * G, budget: null }, "4.1 GB"], [{ bytes: 4.1 * G, grew: null, budget: null }, "4.1 GB"]];
want.forEach(([g, w]) => { if (L.appValue(g) !== w) bad.push(L.appValue(g) + " != " + w); });
if (L.reasonText(by("org.kde.konsole")) !== "Terminal: closing it ends what runs in it") bad.push("terminal");
if (L.reasonText(by("libpod-1a2b3c4d5e6f")) !== "Container: holds your terminal sessions") bad.push("container");
if (L.reasonText(by("plasma-kwin_wayland.service")) !== "Service: keeps the desktop working") bad.push("service");
if (L.reasonText(by("claude")) !== "") bad.push("closable has no reason");
const steps = L.appSteps([{ label: "Google Chrome", value: "4.1 GB" }, { label: "Claude", value: "3.0 GB" }, { label: "Other", value: "1.0 GB" }], st.groups);
if (JSON.stringify(steps.map(s => s.value)) !== JSON.stringify(["3.8 GB · +2.1 GB in 30 min", "2.8 of 2.5 GB budget", "1.0 GB"])) bad.push(JSON.stringify(steps));
bad.forEach(b => console.log("    " + b));
process.exit(bad.length ? 1 : 0);
JS
result "top apps: \"4.1 GB · +2.1 GB in 30 min\" from 0.5 GB growth, \"4.6 of 4.0 GB budget\", reasons for terminal, container, service" $?

# Budgets: 0.5 GB steps from 0.5 GB, one decimal; rows of top apps plus budgets of apps not running.
logic "${FAKE}" <<'JS'
const st = JSON.parse(require("child_process").execFileSync(args[0], ["status"]).toString());
const G = 2 ** 30, bad = [];
const want = [[[null, 4.1 * G, 1], "4.5"], [[null, 4.1 * G, -1], ""], [[null, 0.1 * G, 1], "0.5"], [[4 * G, 0, 1], "4.5"],
  [[4 * G, 0, -1], "3.5"], [[0.5 * G, 0, -1], ""], [[4.25 * G, 0, 1], "4.5"], [[4.25 * G, 0, -1], "4.0"], [[1024 * G, 0, 1], ""]];
want.forEach(([a, w]) => { const g = L.budgetStep(a[0], a[1], a[2]); if (g !== w) bad.push(JSON.stringify(a) + " -> " + g); });
const rows = L.budgetRows(st, st.settings);
const got = rows.map(r => r.id + "|" + L.budgetLine(r)).join("\n");
const exp = ["com.google.Chrome|3.8 GB · No budget", "claude|2.8 GB · 2.5 GB budget", "org.kde.konsole|0.6 GB · No budget",
  "org.mozilla.firefox|Not running · 3.0 GB budget"].join("\n");
if (got !== exp) bad.push(got);
const muted = L.mutedRows(st, st.settings);
if (JSON.stringify(muted) !== JSON.stringify([{ id: "org.kde.konsole", name: "Konsole" }])) bad.push(JSON.stringify(muted));
bad.forEach(b => console.log("    " + b));
process.exit(bad.length ? 1 : 0);
JS
result "budgets: -/+ in 0.5 GB steps from 0.5 GB sent with one decimal; top apps plus budgets of apps not running; muted names" $?

logic <<'JS'
const bad = [];
for (const ok of ["claude", "a", "wine-Programs-Foo", "x.y_z@1+2-3", "A".repeat(200)]) if (!L.settingsId(ok)) bad.push("rejected " + ok);
for (const no of ["wine-Programs-Foo Bar", "", "-x", ".x", "a;b", "it's", "A".repeat(201), "é"]) if (L.settingsId(no)) bad.push("accepted " + no);
bad.forEach(b => console.log("    " + b));
process.exit(bad.length ? 1 : 0);
JS
result "settingsId: the same rule as the settings file (ASCII start, up to 200 of A-Za-z0-9._@+-), spaces and quotes refused" $?

grep -qF 'readonly property bool allowed: Logic.settingsId(modelData.id)' "${UI}/FullView.qml" && grep -qF "Budgets aren't available for this app." "${UI}/FullView.qml" \
    && [[ "$(grep -cF 'visible: allowed' "${UI}/FullView.qml")" -ge 2 ]] && grep -qF 'visible: allowed && modelData.budget !== null' "${UI}/FullView.qml" \
    && grep -qF 'visible: Logic.settingsId(modelData.id)' "${UI}/FullView.qml"
result "settings sheet: -/+/Remove and Unmute only for ids the settings file accepts, else a muted note" $?

logic <<'JS'
const g = [{ id: "a", name: "Same", bytes: 2 * 1073741824 }, { id: "b", name: "Same", bytes: 5 * 1073741824 }, { id: "c", name: "Solo", bytes: 1073741824, budget: 2147483648 }];
const bad = [], steps = [{ label: "Same", value: "x" }, { label: "Solo", value: "y" }, { label: "Same", id: "b", value: "z" }];
const r = L.appSteps(steps, g);
if (r[0].value !== "x") bad.push("duplicate name got " + r[0].value);
if (!/of 2\.0 GB budget/.test(r[1].value)) bad.push("unique name lost: " + r[1].value);
if (r[2].value !== "5.0 GB") bad.push("id match: " + r[2].value);
bad.forEach(b => console.log("    " + b));
process.exit(bad.length ? 1 : 0);
JS
result "appSteps: matched by id; by name only when one group has it, else no extra text" $?

grep -A3 'function readSettings' "${UI}/main.qml" | grep -qF 'if (settingsBusy) return;'
result "readSettings does not start while a change runs" $?

# Settings commands: main.qml's own sq/run/mg and settings functions, run under node; the shell
# command they build is run by bash against a stand-in that prints its arguments, so an id with
# quotes and a ; arrives as one argument; the printed settings are taken, an error is shown.
STUB="$(mktemp -d)"; trap 'rm -rf "${STUB}"' EXIT
printf '#!/usr/bin/env python3\nimport json, sys\nprint(json.dumps(sys.argv[1:]))\n' > "${STUB}/novrin-memory-guard"; chmod +x "${STUB}/novrin-memory-guard"
node - "${UI}/main.qml" "${STUB}" "${FAKE}" <<'JS'
const fs = require("fs"), cp = require("child_process");
const [qml, stub, fake] = process.argv.slice(2), src = fs.readFileSync(qml, "utf8");
const names = ["sq", "run", "mg", "json", "errorOf", "settingsAnswer", "readSettings", "setPauseBackground", "setWarnLow", "unmute", "setBudget"];
const fns = names.map(n => {
  const i = src.indexOf("\n    function " + n + "(");
  let j = src.indexOf("{", i), d = 0;
  do { d += { "{": 1, "}": -1 }[src[j]] || 0; j++; } while (d);
  return src.slice(i, j);
}).join("\n");
const sources = [];
const scope = { runs: 0, pending: {}, settings: {}, settingsError: "", settingsBusy: false, settingsGen: 0,
  i18n: s => s, shell: { connectSource: s => sources.push(s) } };
scope.root = scope;
const F = new Function("scope", "with (scope) { return (function () {" + fns + "\nreturn {" + names.join(",") + "}; })(); }")(scope);
Object.assign(scope, F);  // root.settingsAnswer and the others
const argvOf = s => JSON.parse(cp.execFileSync("bash", ["-c", s], { env: Object.assign({}, process.env, { PATH: stub + ":" + process.env.PATH }) }).toString());
const bad = [], id = "it's; touch x", answer = a => ({ code: 0, stdout: cp.execFileSync(fake, a).toString(), stderr: "" });
const cases = [[() => F.readSettings(), ["settings"]], [() => F.setBudget(id, "4.5"), ["settings", "budget", id, "4.5"]], [() => F.setBudget(id, "off"), ["settings", "budget", id, "off"]],
  [() => F.unmute(id), ["settings", "unmute", id]], [() => F.setPauseBackground(false), ["settings", "pause", "off"]],
  [() => F.setWarnLow(true), ["settings", "warn", "on"]]];
for (const [call, want] of cases) {
  call();
  const s = sources[sources.length - 1];
  let got;
  try { got = argvOf(s); } catch (e) { got = "shell failed"; }
  if (JSON.stringify(got) !== JSON.stringify(want)) bad.push(JSON.stringify(got));
  scope.pending[s](answer(want.map(a => a === id ? "claude" : a)));
}
if (scope.settings.warnLow !== true || scope.settingsBusy || scope.settingsError !== "") bad.push("printed settings not taken");
F.setBudget("claude", "4.5");
scope.pending[sources[sources.length - 1]]({ code: 1, stdout: '{"ok": false, "error": "Could not save the settings."}', stderr: "" });
if (scope.settingsError !== "Could not save the settings." || scope.settings.warnLow !== true) bad.push("error not shown");
bad.forEach(b => console.log("    " + b));
process.exit(bad.length ? 1 : 0);
JS
result "settings commands: built through sq() (an id with ' and ; is one argument), the printed settings are kept, errors are shown" $?

grep -qF 'text: view.store.settingsError' "${UI}/FullView.qml" && grep -qF 'color: Logic.toneColor("attention")' "${UI}/FullView.qml" \
    && grep -qF 'i18n("Pause background work when memory gets short")' "${UI}/FullView.qml" && grep -qF 'i18n("Warn me when memory is nearly full")' "${UI}/FullView.qml" \
    && grep -qF 'text: i18n("Budgets")' "${UI}/FullView.qml" && grep -qF 'text: i18n("Muted")' "${UI}/FullView.qml" \
    && grep -qF 'onClicked: view.store.setBudget(modelData.id, "off")' "${UI}/FullView.qml" && grep -qF 'onClicked: view.store.unmute(modelData.id)' "${UI}/FullView.qml"
result "settings sheet: the two switches, Budgets with -/+/Remove, Muted with Unmute, and the error in amber" $?

python3 - "${PLASMOID}/contents/images/settings.svg" "${UI}/FullView.qml" <<'PY'
import re, sys, xml.etree.ElementTree as ET
raw = open(sys.argv[1], encoding="utf-8").read()
ok = ET.fromstring(raw).tag.endswith("svg") and not re.search(r"clipPath|clip-path|mask|filter", raw, re.I)
ok &= 'icon: Qt.resolvedUrl("../images/settings.svg")' in open(sys.argv[2], encoding="utf-8").read()
sys.exit(0 if ok else 1)
PY
result "the gear: an original SVG without clipPath, clip-path, mask or filter, used by the Settings rail button" $?

if command -v qmllint >/dev/null 2>&1; then
    qmllint "${UI}"/*.qml "${UI}"/kit/*.qml >/dev/null 2>&1
    result "qmllint" $?
else
    echo "skip qmllint (not installed)"
fi

# 1.1.3: opening the window or the popup lands on the dashboard (an instant check-up, no playback),
# not the intro; the button's own check-up still plays step by step.
grep -qF 'onViewOpenChanged: if (viewOpen && phase !== "check") startCheck(true)' "${UI}/main.qml" \
    && grep -qF 'if (viewOpen) startCheck(true);' "${UI}/main.qml" \
    && grep -qF '} else if (root.reducedMotion || instant === true) {' "${UI}/main.qml" \
    && grep -qF 'view.store.startCheck()' "${UI}/FullView.qml"
result "opening the view shows the dashboard at once; the Check button still plays the steps" $?
# 1.1.3: image paths are resolved in FullView, so kit/Tile.qml does not look in ui/kit/../images.
ok=0
grep -qE 'emblem: "\.\./images/|source: "\.\./images/' "${UI}/FullView.qml" && ok=1
grep -qF 'emblem: Qt.resolvedUrl("../images/" + modelData.id + ".svg")' "${UI}/FullView.qml" || ok=1
result "tile emblems and the hero are resolved against FullView (contents/images)" "${ok}"
# 1.1.3: no anchored child inside a Column or Row (Qt ignores the layout and warns).
python3 - "${UI}" <<'PY'
import os, re, sys
bad = []
for root, _, files in os.walk(sys.argv[1]):
    for f in files:
        if not f.endswith(".qml"): continue
        lines = open(os.path.join(root, f), encoding="utf-8").read().split("\n")
        stack = []  # (type, depth)
        depth = 0
        for n, line in enumerate(lines, 1):
            code = line.split("//")[0]
            m = re.match(r"\s*(?:[A-Za-z.]+\.)?([A-Z]\w*)\s*\{", code)
            if m:
                parent = stack[-1][0] if stack else None
                rest = code[m.end():]
                if parent in ("Column", "Row") and re.search(r"anchors\.(fill|centerIn)", rest):
                    bad.append(f"{f}:{n}")
                stack.append((m.group(1), depth))
            depth += code.count("{") - code.count("}")
            while stack and depth <= stack[-1][1]:
                stack.pop()
print("\n".join("     anchored child of a Column/Row: " + b for b in bad))
sys.exit(1 if bad else 0)
PY
result "no item fills or centres itself inside a Column or Row" $?

echo "${pass} passed, ${fail} failed"
[[ ${fail} -eq 0 ]]
