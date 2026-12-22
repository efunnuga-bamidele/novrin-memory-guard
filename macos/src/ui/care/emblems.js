'use strict';
// Original glass emblems, one per section: a thick tinted body, a floating glyph, and light that slides over it.
(function (root) {
  const E = {
    smart: { c: ['#ffc2f4', '#c02bd0', '#4a0f86'], body: 'M120 22C174 22 214 62 214 116S174 210 120 210 26 170 26 116 66 22 120 22Z',
      glyph: '<path d="M120 158C92 138 74 121 74 101c0-15 11-25 24-25 9 0 17 5 22 13 5-8 13-13 22-13 13 0 24 10 24 25 0 20-18 37-46 57Z"/>' },
    cleanup: { c: ['#c9ffb0', '#2f9e4b', '#0c4527'], body: 'M120 18C136 52 204 92 204 142c0 42-36 72-84 72s-84-30-84-72C36 92 104 52 120 18Z',
      glyph: '<path d="M120 84l10 32 32 10-32 10-10 32-10-32-32-10 32-10Z"/><circle cx="160" cy="166" r="9"/><circle cx="84" cy="172" r="6"/>' },
    protection: { c: ['#ffb3d6', '#d1286f', '#5c0c38'], body: 'M120 20C146 38 176 46 206 46c4 78-20 136-86 168C54 182 30 124 34 46c30 0 60-8 86-26Z',
      glyph: '<path d="M120 80a24 24 0 0 1 13 44l8 38H99l8-38a24 24 0 0 1 13-44Z"/>' },
    performance: { c: ['#ffe08a', '#e2761b', '#6b2408'], body: 'M34 150C34 88 72 40 120 40s86 48 86 110c0 28-14 46-36 46H70c-22 0-36-18-36-46Z',
      glyph: '<path d="M72 148a48 48 0 0 1 96 0" fill="none" stroke="#fff" stroke-width="13" stroke-linecap="round"/><path class="swing" d="M114 148l26-46 4 2-16 50a8 8 0 1 1-14-6Z"/>' },
    apps: { c: ['#b5e4ff', '#2276df', '#122a86'], body: 'M100 30a28 28 0 0 1 40 0l70 70a28 28 0 0 1 0 40l-70 70a28 28 0 0 1-40 0l-70-70a28 28 0 0 1 0-40Z',
      glyph: '<rect x="80" y="80" width="34" height="34" rx="10"/><rect x="126" y="80" width="34" height="34" rx="10" opacity=".75"/><rect x="80" y="126" width="34" height="34" rx="10" opacity=".75"/><circle cx="143" cy="143" r="17"/>' },
    clutter: { c: ['#b8fff0', '#1f9c93', '#0b4450'], body: 'M62 36h96l48 46v92a30 30 0 0 1-30 30H62a30 30 0 0 1-30-30V66a30 30 0 0 1 30-30Z',
      glyph: '<rect x="70" y="124" width="100" height="42" rx="10"/><rect x="80" y="100" width="80" height="16" rx="8" opacity=".75"/><rect x="92" y="78" width="56" height="14" rx="7" opacity=".5"/>' },
    lens: { c: ['#cbb8ff', '#6236e0', '#210d6e'], body: 'M72 24h96a48 48 0 0 1 48 48v96a48 48 0 0 1-48 48H72a48 48 0 0 1-48-48V72a48 48 0 0 1 48-48Z',
      glyph: '<path d="M120 72a48 48 0 1 0 48 48h-48Z"/><path d="M132 66a48 48 0 0 1 42 42h-42Z" opacity=".7"/>' },
    memory: { c: ['#a5bdff', '#3554d1', '#16206b'], body: 'M66 40h108a26 26 0 0 1 26 26v108a26 26 0 0 1-26 26H66a26 26 0 0 1-26-26V66a26 26 0 0 1 26-26Z',
      glyph: '<rect x="82" y="82" width="76" height="76" rx="16" fill="none" stroke="#fff" stroke-width="11"/><rect x="104" y="104" width="32" height="32" rx="8"/>' },
  };
  let n = 0;
  /** The emblem's SVG markup. All of it is fixed text from this file, never data from a scan. */
  function markup(id) {
    const e = E[id], k = `em${++n}`;
    return `<svg viewBox="0 0 240 240" aria-hidden="true" class="em"><defs>
<linearGradient id="${k}b" x1=".2" y1="0" x2=".75" y2="1"><stop offset="0" stop-color="${e.c[0]}" stop-opacity=".92"/><stop offset=".45" stop-color="${e.c[1]}" stop-opacity=".9"/><stop offset="1" stop-color="${e.c[2]}"/></linearGradient>
<linearGradient id="${k}r" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#fff" stop-opacity=".95"/><stop offset=".4" stop-color="#fff" stop-opacity=".12"/><stop offset="1" stop-color="${e.c[0]}" stop-opacity=".8"/></linearGradient>
<linearGradient id="${k}g" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#fff"/><stop offset="1" stop-color="${e.c[0]}"/></linearGradient>
<radialGradient id="${k}h" cx=".5" cy="0" r=".75"><stop offset="0" stop-color="#fff" stop-opacity=".62"/><stop offset="1" stop-color="#fff" stop-opacity="0"/></radialGradient>
<filter id="${k}s" x="-40%" y="-40%" width="180%" height="190%"><feDropShadow dx="0" dy="9" stdDeviation="8" flood-color="${e.c[2]}" flood-opacity=".75"/></filter>
<clipPath id="${k}c"><path d="${e.body}"/></clipPath></defs>
<path d="${e.body}" fill="${e.c[2]}" transform="translate(0 11)" opacity=".85"/><path d="${e.body}" fill="url(#${k}b)"/>
<g clip-path="url(#${k}c)"><ellipse cx="120" cy="30" rx="112" ry="70" fill="url(#${k}h)"/><rect class="sheen" x="-90" y="-20" width="54" height="290" fill="#fff" opacity=".2" transform="rotate(18 0 120)"/></g>
<path d="${e.body}" fill="none" stroke="url(#${k}r)" stroke-width="3"/><g class="glyph" fill="url(#${k}g)" filter="url(#${k}s)">${e.glyph}</g></svg>`;
  }
  const api = { markup, ids: Object.keys(E), color: (id) => E[id].c };
  if (typeof module === 'object' && module.exports) module.exports = api; else root.emblems = api;
}(typeof window === 'undefined' ? globalThis : window));
