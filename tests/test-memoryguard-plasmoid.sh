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
const L = new Function(src + "; return { TILES, TONES, toneColor, mgLayout, doneLayout, parseLines, replay, gb, pressure, logRows };")();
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
ALLOWED = {("status",), ("check",), ("close", "ID"), ("pause",), ("resume",), ("log", "--days", "7")}
src = "\n".join(f.read_text(encoding="utf-8") for f in sorted(pathlib.Path(sys.argv[1]).rglob("*.qml")))
bad = []
for line in ('function mg(args, done) { return run(["novrin-memory-guard"].concat(args), done); }',
             'function openWindow() { run(["plasmawindowed", "org.novrin.memoryguard"], () => {}); }'):
    if line not in src: bad.append("wrapper changed: " + line)
if len(re.findall(r"(?<!function )\brun\(", src)) != 2: bad.append("run( used outside mg() and openWindow()")
if len(re.findall(r"\bconnectSource\(", src)) != 1: bad.append("connectSource used outside run()")
seen = set()
for m in re.finditer(r"\bmg\(\[([^\]]*)\]", src):
    args = tuple("ID" if a.strip() == "id" else a.strip().strip('"') for a in m.group(1).split(","))
    seen.add(args)
    if args not in ALLOWED: bad.append(f"mg{args}")
if seen != ALLOWED: bad.append(f"not every command is used: {sorted(ALLOWED - seen)}")
if re.search(r"\bmg\((?!\[|args|\))", src): bad.append("mg called without a literal list")
for b in bad: print("   ", b)
sys.exit(0 if not bad else 1)
PY
result "commands: only novrin-memory-guard status, check, close ID, pause, resume, log --days 7 and plasmawindowed org.novrin.memoryguard" $?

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
ok &= "readonly property var closable: (store.status.groups || []).filter(g => g.closable)" in full
sheet = full[full.index("id: closeSheet"):full.index("id: logSheet")]
ok &= full.count("closeGroup(") == 1 and "view.store.closeGroup(modelData.id)" in sheet and "model: view.closable" in sheet
ok &= re.search(r'function closeGroup\(id\) \{.*?mg\(\["close", id\]', main, re.S) is not None and 'i18n("Closed")' in main
sys.exit(0 if ok else 1)
PY
result "Close an app: a dialog of closable groups with the honest text; Close runs close ID and shows Closed or the error" $?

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
ok &= names == ["Check-up", "Apps", "Background work", "History"] and "text: modelData.name" in full
ok &= "Accessible.name: i18n(\"Close %1\", modelData.name)" in full
sys.exit(0 if ok else 1)
PY
result "accessibility: rail buttons Check-up, Apps, Background work, History and every button have names" $?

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

! grep -qiE 'clipPath|clip-path|mask|filter' "${PLASMOID}"/contents/images/*
result "emblems: no clipPath, clip-path, mask or filter (QtSvg ignores them)" $?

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

grep -qF 'Plasmoid.status: level === "high" ? PlasmaCore.Types.NeedsAttentionStatus' "${UI}/main.qml" \
    && grep -qF 'visible: root.level === "mild" || root.level === "high"' "${UI}/main.qml" \
    && grep -qF 'i18n("%1 available · memory pressure %2%"' "${UI}/main.qml"
result "tray: the icon follows the level (ok, mild, high) and the tooltip gives available memory and pressure" $?

ok=0
for want in 'Name=Memory Guard' 'GenericName=Memory watchdog' 'Exec=plasmawindowed org.novrin.memoryguard' 'Icon=org.novrin.memoryguard' 'Categories=System;Monitor;' 'Type=Application'; do
    grep -qxF "${want}" "${DESKTOP}" || { echo "    missing ${want}"; ok=1; }
done
result "desktop entry: Memory Guard, Memory watchdog, opens plasmawindowed org.novrin.memoryguard" "${ok}"

! grep -qE 'on[A-Za-z]+Changed: *(\{ *)?if \(expanded\)' "${UI}/main.qml"
result "onExpandedChanged reads root.expanded, not a bare expanded" $?

# GB is 2^30 bytes with one decimal (docs/cli.md).
out="$(logic <<'JS'
console.log(L.gb(4100000000) + "|" + L.gb(1073741824));
JS
)"
[[ "${out}" == "3.8 GB|1.0 GB" ]]
result "gb(): a GB is 2^30 bytes, one decimal (4100000000 -> 3.8 GB)" $?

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

if command -v qmllint >/dev/null 2>&1; then
    qmllint "${UI}"/*.qml "${UI}"/kit/*.qml >/dev/null 2>&1
    result "qmllint" $?
else
    echo "skip qmllint (not installed)"
fi

echo "${pass} passed, ${fail} failed"
[[ ${fail} -eq 0 ]]
