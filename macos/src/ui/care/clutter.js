'use strict';
// My Clutter's pages. These are personal files: nothing is ticked and Smart Care never removes any.
(() => {
  const group = (result, id) => ((result && result.groups) || []).find((g) => g.id === id);
  const items = (result, id) => { const g = group(result, id); return g ? g.items.filter((i) => i.blocked == null) : []; };
  const partial = (result) => !!(result && result.limits && result.limits.length);
  const onlyDownloads = (result) => !!(result && result.data && result.data.smart);
  /** { sets, extra: copies beyond the first of each set, bytes: what those copies take } */
  function copies(list) {
    const seen = new Set(), out = { sets: 0, extra: 0, bytes: 0 };
    for (const i of list) if (seen.has(i.set)) { out.extra++; out.bytes += i.bytes; } else { seen.add(i.set); out.sets++; }
    return out;
  }

  function tiles(result) {
    const R = careRules, none = partial(result) ? 'None found in the places that could be checked' : 'None found';
    const tile = (id, title, say, more) => {
      const list = items(result, id);
      if (!group(result, id)) return { title, sub: 'Smart Care checks only Downloads. Scan to check your other folders too.', button: 'Scan', onClick: (api) => api.rescan(), ...more };
      return { title, sub: list.length ? say(list) : none, groups: list.length ? [id] : null, ...more };
    };
    const sized = (one, many) => (list) => `${R.plural(list.length, one, many)}, ${R.human(R.bytes(list))}`;
    return [
      tile('duplicates', onlyDownloads(result) ? 'Duplicate downloads' : 'Duplicates', (list) => {
        const c = copies(list);
        return `${R.plural(c.extra, 'extra copy', 'extra copies')}. Keeping one of each could free up to ${R.human(c.bytes)}.`;
      }, { wide: true }),
      tile('similar', 'Similar photos', (list) => `${R.plural(list.length, 'photo')} in ${R.plural(copies(list).sets, 'set')}, ${R.human(R.bytes(list))}`),
      tile('large', 'Large and old files', sized('file')),
      tile('downloads', 'Old downloads', sized('item')),
    ];
  }

  function summary(result) {
    const any = ((result && result.groups) || []).some((g) => items(result, g.id).length);
    if (any) return { headline: 'Some files are worth a look', sub: 'Nothing is ticked until you tick it. What you remove goes to the Trash.' };
    return partial(result) ? { headline: 'Nothing found so far', sub: 'Some places could not be checked. They are listed below.' }
      : { headline: 'Nothing to sort out', sub: onlyDownloads(result) ? 'Only Downloads was checked.' : 'No copies, similar photos, large files or old downloads were found.' };
  }

  function smart(result) {
    const R = careRules, extra = copies(items(result, 'duplicates')).extra, old = items(result, 'downloads').length;
    if (extra) return { value: R.plural(extra, onlyDownloads(result) ? 'duplicate download' : 'duplicate file'), sub: 'to review', ids: [] };
    if (old) return { value: R.plural(old, 'old download'), sub: 'to review', ids: [] };
    return partial(result) ? { value: 'Not fully checked', sub: 'Review shows what could not be read', ids: [] }
      : { value: 'No duplicates found', sub: onlyDownloads(result) ? 'in Downloads' : 'in your folders', ids: [] };
  }

  Care.define({ id: 'clutter', nav: 'My Clutter', title: 'My Clutter',
    tagline: 'Find the large, old and repeated files in your own folders, then decide what goes.',
    features: ['Files you have more than once', 'Photos that look almost the same', 'Files of 50 MB or more', 'Downloads left alone for 30 days'],
    verb: 'Looking through your files…', summary, tiles, smart });
})();
