// Memory Guard: the window's pure logic (no QML types), so tests can evaluate it under node.
// The tiles in the CLI's order, the 3x3 placement while checking (mgLayout, as approved in the
// design mockup), the 3x2 placement when done, and the replay of `novrin-memory-guard check` events.
// Original Novrin work.
.pragma library

// c: [c1 highlight, c2 body, c3 shadow] from the shared tile palettes.
var TILES = [
    { id: "memory", name: "Memory", verb: "Reading memory…", c: ["#a5bdff", "#3554d1", "#16206b"] },
    { id: "apps", name: "Top apps", verb: "Finding the biggest apps…", c: ["#c4b5fd", "#6d5bd6", "#271d6e"] },
    { id: "background", name: "Background work", verb: "Checking background work…", c: ["#99f6e4", "#14b8a6", "#0b4f57"] },
    { id: "swap", name: "Swap", verb: "Checking compressed swap…", c: ["#a5f3fc", "#0891b2", "#0b3a52"] },
    { id: "safety", name: "Safety net", verb: "Checking the safety net…", c: ["#a8dcff", "#3554d1", "#0f8a86"] },
    { id: "history", name: "History", verb: "Reading the log…", c: ["#b8c4ff", "#4f5fe0", "#1c1f6b"] }
];

var TONES = { ok: "#2dd4bf", attention: "#fbbf24", unknown: "#94a3b8" };
function toneColor(tone) { return TONES[tone] || TONES.unknown; }

// While checking: a 3x3 grid; the active tile spans 2x2 (rows 0-1 for the first three tiles,
// rows 1-2 after; columns 0-1 for even tiles, 1-2 for odd), the others fill the free cells in
// reading order. Returns one {r, c, span} per tile (0-based).
function mgLayout(active) {
    var r0 = active < 3 ? 0 : 1, c0 = active % 2 === 0 ? 0 : 1, free = [], out = [], k = 0;
    for (var r = 0; r < 3; r++)
        for (var c = 0; c < 3; c++)
            if (!(r >= r0 && r <= r0 + 1 && c >= c0 && c <= c0 + 1)) free.push([r, c]);
    for (var i = 0; i < TILES.length; i++) {
        if (i === active) { out.push({ r: r0, c: c0, span: 2 }); continue; }
        var cell = free[k++];
        out.push({ r: cell[0], c: cell[1], span: 1 });
    }
    return out;
}
// Done: 3 columns x 2 rows in reading order.
function doneLayout() {
    return TILES.map(function (t, i) { return { r: Math.floor(i / 3), c: i % 3, span: 1 }; });
}

// `check` prints JSON lines; anything that is not a JSON object is skipped.
function parseLines(text) {
    return String(text || "").split("\n").map(function (line) {
        try { var o = JSON.parse(line); return o && typeof o === "object" ? o : null; } catch (e) { return null; }
    }).filter(function (o) { return o !== null; });
}

// What the window shows after the first `shown` events: per tile its steps and result, the active
// tile (the first without a result), the steps shown of all steps, and the done event.
function replay(events, shown) {
    var tiles = TILES.map(function () { return { steps: [], result: null }; });
    var index = {}, stepsShown = 0, stepsTotal = 0, done = null;
    TILES.forEach(function (t, i) { index[t.id] = i; });
    events.forEach(function (e, n) {
        if (e.event === "step" && e.tile in index) {
            stepsTotal++;
            if (n < shown) { stepsShown++; tiles[index[e.tile]].steps.push({ label: String(e.label), value: String(e.value) }); }
        } else if (n < shown && e.event === "tile" && e.tile in index) {
            tiles[index[e.tile]].result = { result: String(e.result || ""), sub: String(e.sub || ""),
                                           tone: e.tone in TONES ? e.tone : "unknown", chip: String(e.chip || "") };
        } else if (n < shown && e.event === "done") {
            done = { tone: e.tone in TONES ? e.tone : "unknown", headline: String(e.headline || "") };
        }
    });
    var active = 0;
    while (active < TILES.length - 1 && tiles[active].result !== null) active++;
    return { tiles: tiles, active: active, stepsShown: stepsShown, stepsTotal: stepsTotal, done: done };
}

function gb(bytes) { return (Number(bytes) / 1073741824).toFixed(1) + " GB"; }
function pressure(status) {
    var p = status && status.pressure && status.pressure.some;
    return p && typeof p.avg10 === "number" ? Math.round(p.avg10) : null;
}
// The log dialog shows what the guard did (actions) and the warnings (triggers), not snapshots.
function logRows(entries) {
    return (entries || []).filter(function (e) { return e.kind === "action" || e.kind === "trigger"; })
        .map(function (e) {
            return { time: e.time || "", what: e.what ? String(e.what)
                     : "Memory got tight" + (e.level ? " (level " + e.level + ")." : ".") };
        });
}

// --- 1.1.0: tray, growth, budgets, reasons, settings (docs/cli.md "1.1.0 additions") ---
var GIB = 1073741824;
var HALF_GIB = 536870912;

// The tray: attention (amber dot, NeedsAttentionStatus) when memory is tight or an app is over
// its budget. s is `status --brief` or `status`.
function needsAttention(s) {
    return !!s && (s.level === "mild" || s.level === "high" || (s.overBudget || []).length > 0);
}
function pressureWord(level) { return level === "high" ? "high" : level === "mild" ? "rising" : "low"; }
// A group's name from the last full status (brief has no names), else its id.
function nameOf(status, id) {
    var g = ((status && status.groups) || []).filter(function (x) { return x.id === id; })[0];
    return g ? String(g.name) : String(id);
}
// "3.4 GB free · pressure low", plus " · Claude over budget" for the first app over budget.
function traySub(s, status) {
    var t = gb(s.memory.available) + " free · pressure " + pressureWord(s.level);
    var over = s.overBudget || [];
    return over.length ? t + " · " + nameOf(status, over[0]) + " over budget" : t;
}

// A group's size as the window shows it: "4.1 GB", "4.6 of 4.0 GB budget", plus
// " · +2.1 GB in 30 min" when it grew by 0.5 GB or more.
function appValue(g) {
    var t = typeof g.budget === "number" && g.budget > 0
        ? (Number(g.bytes) / GIB).toFixed(1) + " of " + gb(g.budget) + " budget" : gb(g.bytes);
    if (typeof g.grew === "number" && g.grew >= HALF_GIB) t += " · +" + gb(g.grew) + " in 30 min";
    return t;
}
var REASONS = {
    terminal: "Terminal: closing it ends what runs in it",
    container: "Container: holds your terminal sessions",
    service: "Service: keeps the desktop working"
};
// Why a group has no Close button ("" when it can be closed or the reason is unknown).
function reasonText(g) { return g.closable ? "" : (REASONS[g.reason] || ""); }
// The apps tile's steps (label = group name) with the size, budget and growth of that group.
function appSteps(steps, groups) {
    var all = groups || [];
    return (steps || []).map(function (s) {
        var g;
        if (s.id !== undefined && s.id !== null) {
            g = all.filter(function (x) { return x.id === s.id; })[0];
        } else {
            // The check's step events carry only the name: match it when exactly one group has it.
            var named = all.filter(function (x) { return x.name === s.label; });
            g = named.length === 1 ? named[0] : undefined;
        }
        return g ? { label: s.label, value: appValue(g) } : s;
    });
}

// The settings file accepts budgets and mutes only for these ids (the Python side's settings.ID_RE).
function settingsId(id) { return /^[A-Za-z0-9][A-Za-z0-9._@+-]{0,199}$/.test(String(id)); }

// Budgets: 0.5 GB steps, at least 0.5 GB, at most 1024 GB. The next budget as the command takes
// it (one decimal, "4.5"), or "" when there is none that way. Without a budget, + starts at the
// app's size rounded up to the next 0.5 GB and - is not offered.
function budgetStep(budget, bytes, dir) {
    var h;
    if (typeof budget !== "number" || budget <= 0) {
        if (dir < 0) return "";
        h = Math.max(1, Math.ceil(Number(bytes || 0) / HALF_GIB - 1e-9));
    } else {
        h = dir > 0 ? Math.floor(budget / HALF_GIB + 1e-9) + 1 : Math.ceil(budget / HALF_GIB - 1e-9) - 1;
    }
    return h < 1 || h > 2048 ? "" : (h / 2).toFixed(1);
}
// The Budgets list: the top apps (kind app) of status, then budgets of apps not running.
function budgetRows(status, settings) {
    var budgets = (settings && settings.budgets) || {}, seen = {};
    var rows = ((status && status.groups) || []).filter(function (g) { return g.kind === "app"; })
        .map(function (g) {
            seen[g.id] = true;
            return { id: g.id, name: String(g.name), bytes: g.bytes, budget: g.id in budgets ? budgets[g.id] : null };
        });
    Object.keys(budgets).sort().forEach(function (id) {
        if (!seen[id]) rows.push({ id: id, name: id, bytes: null, budget: budgets[id] });
    });
    return rows;
}
// "4.1 GB · No budget", "4.1 GB · 4.5 GB budget", "Not running · 3.0 GB budget".
function budgetLine(row) {
    return (row.bytes === null ? "Not running" : gb(row.bytes)) + " · "
        + (row.budget === null ? "No budget" : gb(row.budget) + " budget");
}
function mutedRows(status, settings) {
    return ((settings && settings.muted) || []).map(function (id) { return { id: id, name: nameOf(status, id) }; });
}
