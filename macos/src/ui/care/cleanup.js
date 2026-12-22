'use strict';
{
  const R = window.careRules;
  const QUICK = ['caches', 'browser', 'logs']; // the only groups Smart Care may clean
  const can = (items) => items.filter(R.tickable);
  const unread = (result) => result.groups.some((g) => g.unread);

  /** A group in one line; a folder that could not be read is never called empty. */
  function line(g) {
    const items = can(g.items);
    if (items.length) return `${R.human(R.bytes(items))} · ${R.plural(items.length, 'item')}${g.unread ? ' · not all could be read' : ''}`;
    if (g.unread) return 'Could not be read';
    return g.items.length ? 'Nothing here that can be removed' : 'Nothing here';
  }

  Care.define({
    id: 'cleanup', nav: 'Junk Cleanup', title: 'Junk Cleanup', verb: 'Looking for leftovers…',
    tagline: 'Get back the space taken by files your apps can make again.',
    features: ['App and browser caches', 'Old logs', 'Developer leftovers', 'Mail copies and the Trash'],
    summary(result) {
      const items = can(R.itemsOf(result)), ticked = items.filter((i) => i.selected);
      const missed = unread(result);
      if (!items.length) {
        return missed ? { headline: 'Nothing found in the folders that could be read', sub: 'Some folders could not be read. See below.' }
          : { headline: 'No junk found', sub: 'There is nothing to clean up right now.' };
      }
      return { headline: `${R.human(R.bytes(items))} could be cleared`,
        sub: ticked.length ? `${R.human(R.bytes(ticked))} is ticked for you. Review the rest before you remove it.` : 'Nothing is ticked for you. Review each area and choose.' };
    },
    tiles: (result) => result.groups.map((g) => ({ title: g.title, sub: line(g), groups: [g.id] })),
    smart(result, ticked) {
      const items = can(R.itemsOf(result, QUICK));
      const picks = items.filter((i) => i.selected && (!ticked || ticked.has(i.id)));
      if (picks.length) return { value: `${R.human(R.bytes(picks))} of junk`, sub: 'safe to clean', ids: picks.map((i) => i.id) };
      if (items.length) return { value: `${R.human(R.bytes(items))} to review`, sub: 'nothing is ticked', ids: [] };
      return { value: 'No junk found', sub: unread(result) ? 'but some folders could not be read' : 'in caches and logs', ids: [] };
    },
  });
}
