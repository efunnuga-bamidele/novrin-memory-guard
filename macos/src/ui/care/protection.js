'use strict';
{
  const R = window.careRules;

  function line(g) {
    const items = g.items.filter(R.tickable), waiting = g.items.length - items.length;
    if (items.length) return `${R.plural(items.length, 'file')} · ${R.human(R.bytes(items))}${waiting ? ' · some browsers are still open' : ''}`;
    if (waiting) return g.items.find((i) => !R.tickable(i)).blocked;
    return g.unread ? 'Could not be read' : 'Nothing found';
  }

  /** The four cards. `links` are the privacy panes of the permissions card. */
  function tiles(result) {
    const { shield, permissions } = result.data;
    const malware = shield.installed
      ? { title: 'Malware scan', sub: 'Novrin Shield does the malware scan. Memory Guard does not look for malware.', button: 'Open Shield' }
      : { title: 'Malware scan', sub: 'This is done by Novrin Shield, a separate app that is not installed. Memory Guard does not look for malware.', button: 'Get Shield' };
    malware.onClick = async (api) => { const r = await api.act('openShield'); api.toast(r.message || r.error); };
    return [malware, ...result.groups.map((g) => ({ title: g.title, sub: line(g), groups: [g.id] })),
      { title: 'App permissions', sub: 'See which apps may use each of these, in System Settings.', links: permissions }];
  }

  Care.define({
    id: 'protection', nav: 'Protection', title: 'Protection', verb: 'Checking your browsers…',
    tagline: 'Decide what your browsers remember and what your apps may use.',
    features: ['Browsing history and cookies', 'App permissions', 'Malware scan with Novrin Shield'],
    summary(result) {
      const n = R.itemsOf(result).length;
      if (n) return { headline: 'Browsing data to review', sub: 'Nothing is ticked. Choose what to remove; bookmarks and saved passwords are never offered.' };
      return { headline: result.groups.some((g) => g.unread) ? 'Some browsing data could not be read' : 'No browsing data found', sub: 'You can still check app permissions and malware below.' };
    },
    tiles,
    // Tiles hold one button each and the permissions card needs one for each pane, so the cards are drawn here.
    render(host, result, api) {
      const cards = api.el('div', 'cards');
      tiles(result).forEach((t, i) => {
        const card = api.el('section', 'card'); card.style.setProperty('--i', i);
        card.append(api.emblem('protection', 'card-em'), api.el('h2', null, t.title), api.el('p', null, t.sub));
        const buttons = t.links ? t.links.map((l) => api.button('chip-btn', l.name, () => window.care.openPrivacy(l.id)))
          : [api.button('chip-btn', t.button || 'Review', () => (t.onClick ? t.onClick(api) : api.review(t.groups)))];
        for (let n = 0; n < buttons.length; n += 2) { const row = api.el('div', 'card-row'); row.append(...buttons.slice(n, n + 2)); card.append(row); }
        cards.append(card);
      });
      host.append(cards);
    },
    smart(result) {
      const n = R.itemsOf(result).length;
      if (n) return { value: 'Browsing data to review', sub: 'nothing is removed unless you choose it', ids: [] };
      return result.groups.some((g) => g.unread) ? { value: 'Not fully checked', sub: 'some browsing data could not be read', ids: [] }
        : { value: 'No browsing data found', sub: 'Memory Guard does not look for malware', ids: [] };
    },
  });
}
