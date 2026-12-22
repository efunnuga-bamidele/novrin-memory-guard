'use strict';
// Performance: switching the person's own background items, and the upkeep tasks. Everything exported here can
// be called by the window, so each argument is checked against a fixed table or the files on disk.
const fs = require('fs');
const { TASKS, LABEL, APPLE, NOVRIN, agentsDir, readAgents, launchState } = require('../scan/performance');

const no = (error) => ({ ok: false, error });
const real = (dir) => { try { return fs.realpathSync(dir) === dir; } catch { return false; } };

/** Turns one of the person's own background items on or off. Its file is never touched. */
async function setAgent(arg, { home, run }) {
  const { label, on } = arg || {};
  if (typeof label !== 'string' || !LABEL.test(label) || typeof on !== 'boolean') return no('That is not a background item.');
  if (APPLE.test(label) || NOVRIN.test(label)) return no('Memory Guard does not change this one.');
  const dir = agentsDir(home);
  const agent = real(dir) && (await readAgents(dir, run)).find((a) => a.label === label && !a.link);
  if (!agent) return no('It is no longer among your background items. Scan again.');
  const user = `gui/${process.getuid()}`, ctl = (...args) => run('/bin/launchctl', args);
  if (on) { if (await ctl('enable', `${user}/${label}`) != null) await ctl('bootstrap', user, agent.file); }
  else if (await ctl('disable', `${user}/${label}`) != null) await ctl('bootout', `${user}/${label}`);
  // launchctl also fails when there was nothing to do, so only the state afterwards says whether this worked.
  const now = await launchState(run);
  if (!now.disabled || !now.loaded) return no('macOS did not say whether that worked. Scan again.');
  const state = { disabled: now.disabled.get(label) ?? agent.off, loaded: now.loaded.has(label) };
  if (state.disabled === on) return { ...no(on ? 'macOS did not turn it on.' : 'macOS did not turn it off.'), state };
  if (state.loaded !== on) return { ...no(on ? 'It is on, but macOS has not started it. It may start when you next log in.' : 'It will not start again, but it is still running for now.'), state };
  return { ok: true, state };
}

async function openLoginItems(_arg, { shell }) {
  await shell.openExternal('x-apple.systempreferences:com.apple.LoginItems-Settings.extension');
  return { ok: true };
}

/** Runs one task from the table, after a confirm. A declined confirm or password prompt is not an error. */
async function runTask(id, { run, admin, confirm }) {
  const task = TASKS.find((t) => t.id === id);
  if (!task) return no('Unknown task.');
  if (!(await confirm({ message: `${task.name}?`, detail: task.detail, button: task.button }))) return no(null);
  if (task.command) {
    const r = await admin(task.command, task.prompt);
    if (r.cancelled) return no(null);
    return r.ok ? { ok: true } : no('macOS reported a problem, so this may not have finished.');
  }
  return (await run(...task.run, 5 * 60e3)) == null ? no('macOS reported a problem, so this may not have finished.') : { ok: true };
}

module.exports = { setAgent, openLoginItems, runTask };
