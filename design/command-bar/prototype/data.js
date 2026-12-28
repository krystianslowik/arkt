/* Synthetic data only. No real browsing data. */
const ICO = {
  search: '<svg class="ico" viewBox=".2 .2 16 16"><circle cx="7" cy="7" r="4.6"/><path d="M10.5 10.5 14 14"/></svg>',
  clock: '<svg class="ico" viewBox="0 0 16 16"><circle cx="8" cy="8" r="6"/><path d="M8 4.8V8l2.2 1.5"/></svg>',
  go: '<svg class="ico" viewBox="0 0 16 16"><circle cx="8" cy="8" r="6"/><path d="M2.4 8h11.2M8 2.2c2 1.7 2.9 3.6 2.9 5.8S10 12.1 8 13.8M8 2.2C6 3.9 5.1 5.8 5.1 8S6 12.1 8 13.8"/></svg>',
  clip: '<svg class="ico" viewBox="0 0 16 16"><rect x="3.5" y="3" width="9" height="10.5" rx="1.8"/><path d="M6 3V2.4h4V3M6 7.5h4M6 10h2.5"/></svg>',
  folder: '<svg class="ico" viewBox="0 0 16 16"><path d="M2 4.6c0-.9.7-1.6 1.6-1.6h2.6l1.4 1.5h4.8c.9 0 1.6.7 1.6 1.6v5.3c0 .9-.7 1.6-1.6 1.6H3.6c-.9 0-1.6-.7-1.6-1.6z"/></svg>',
  puzzle: '<svg class="ico" viewBox="-.25 -.5 16 16"><path d="M6.2 3.4a1.3 1.3 0 0 1 2.6 0V4.5h2.6c.6 0 1.1.5 1.1 1.1v1.7h-1a1.3 1.3 0 0 0 0 2.6h1v1.8c0 .6-.5 1.1-1.1 1.1H9.3v-1a1.3 1.3 0 0 0-2.6 0v1H4.1c-.6 0-1.1-.5-1.1-1.1V5.6c0-.6.5-1.1 1.1-1.1h2.1z"/></svg>',
  cmd: '<svg class="ico" viewBox="0 0 16 16"><path d="M6 6h4v4H6zM6 6V4.25A1.75 1.75 0 1 0 4.25 6zM10 6h1.75A1.75 1.75 0 1 0 10 4.25zM10 10v1.75A1.75 1.75 0 1 0 11.75 10zM6 10H4.25A1.75 1.75 0 1 0 6 11.75z"/></svg>',
  ret: '<svg class="ico" viewBox="0 0 16 16" style="width:12px;height:12px"><path d="M12.5 4v4.5h-9M6 6l-2.5 2.5L6 11"/></svg>',
};
const fav = (c, ch) => `<span class="fav ${c}">${ch}</span>`;
const esc = s => s.replace(/&/g, '&amp;').replace(/</g, '&lt;');
/* Bold the query match in a title. */
const hl = (t, q) => {
  if (!q) return esc(t);
  const i = t.toLowerCase().indexOf(q.toLowerCase());
  return i < 0 ? esc(t) : esc(t.slice(0, i)) + '<b>' + esc(t.slice(i, i + q.length)) + '</b>' + esc(t.slice(i + q.length));
};

/* Row: k = tab | fold | hist | ext | sugg | lit | url | paste, ic = slot html, t, u (secondary), w (when) */
const R = {
  lin:  { k: 'tab', ic: fav('f-lin', 'L'), t: 'Cycle 42 · Linear', u: 'linear.app/acme/cycle/42', w: '2 min' },
  gh:   { k: 'tab', ic: fav('f-gh', 'G'), t: 'acme/atlas · Pull requests', u: 'github.com/acme/atlas/pulls', w: '12 min' },
  road: { k: 'tab', ic: fav('f-doc', 'D'), t: 'Q4 roadmap', u: 'docs.example.com/q4-roadmap', w: '1 h' },
  wwdc: { k: 'tab', ic: fav('f-apple', 'W'), t: 'WWDC session: AppKit 120Hz', u: 'developer.example.com/videos/play/wwdc', w: '3 h' },
  git:  { k: 'tab', ic: fav('f-git', 'g'), t: 'Git - Branches in a Nutshell', u: 'git-scm.com/book/en/v2/Git-Branching-Branches-in-a-Nutshell', w: '1 h' },
  mail: { k: 'hist', ic: ICO.clock, t: 'Inbox (3)', u: 'mail.example.com/u/0', w: 'Yesterday' },
  hbook:{ k: 'hist', ic: ICO.clock, t: 'Git - Book', u: 'git-scm.com/book/en/v2', w: 'Yesterday' },
  cheat:{ k: 'hist', ic: ICO.clock, t: 'Git Cheat Sheet', u: 'training.example.com/downloads/git-cheat-sheet.pdf', w: 'Monday' },
  hmaps:{ k: 'hist', ic: ICO.clock, t: 'Trail map · Lake District', u: 'maps.example.com/trails/lake-district', w: 'Sunday' },
  fold: { k: 'fold', ic: ICO.folder, t: 'Git reading list', u: '6 tabs' },
  ext:  { k: 'ext', ic: ICO.puzzle, t: 'Git Pilot', u: 'Pull request shortcuts in your toolbar' },
  s1:   { k: 'sugg', ic: ICO.search, t: 'git rebase onto' },
  s2:   { k: 'sugg', ic: ICO.search, t: 'git stash pop' },
  paste:{ k: 'paste', ic: ICO.clip, t: 'Paste and Go', u: 'example.com/notes/2026/launch-checklist' },
};
const LONG_T = 'A very long page title that keeps going well past the width of any sensible results list: Part 2 of 14, notes on layout, measurement and the cost of reflow in large documents · The Engineering Blog';
const LONG_U = 'https://www.example-engineering-blog.com/2026/11/24/a-very-long-path/with/many/segments/and-a-query?utm_source=newsletter&utm_medium=email&utm_campaign=autumn-digest&ref=sidebar#section-reflow-cost';
const W = (k, ic, t, u, w) => ({ k, ic, t, u, w });
/* Worst case: a long typed address, all five groups full, long titles and URLs, short ones, CJK. The rows match "layout". */
const ADDR = 'https://docs.example.com/library/archive/field-guide/2026/layout-and-typography/chapter-07-measuring-text?view=print&lang=en-GB#section-reflow-cost';
const WORST = [
  W('tab', fav('f-blog', 'E'), LONG_T, LONG_U, '4 min'),
  W('tab', fav('f-doc', 'D'), 'Layout', 'docs.example.com/layout', '1 h'),
  W('tab', fav('f-lin', 'L'), 'レイアウトエンジンの設計と実装 – 第3章 リフローのコスト', 'layout.example.jp/book/3', '3 h'),
  W('tab', fav('f-apple', 'A'), 'Auto Layout Guide: Anatomy of a Constraint, Priorities and Content Hugging', 'developer.example.com/library/archive/documentation/UserExperience', '5 h'),
  W('hist', ICO.clock, 'CSS Grid layout: a complete guide with live examples and 40 patterns', 'css-tricks.example.com/snippets/css/complete-guide-grid', 'Yesterday'),
  W('hist', ICO.clock, LONG_T.replace('Part 2', 'Part 3'), LONG_U.replace('autumn', 'winter'), 'Yesterday'),
  W('hist', ICO.clock, 'Layout shift: why it happens and how to stop it', 'web.example.dev/articles/cls', 'Monday'),
  W('hist', ICO.clock, 'Flexbox layout cheat sheet', 'flexbox.example.com', 'Monday'),
  W('hist', ICO.clock, 'Masonry layout without JavaScript', 'example.com/blog/masonry', 'Sunday'),
  W('hist', ICO.clock, 'Layout engines compared', 'example.org/wiki/Layout_engine', 'Last week'),
  W('fold', ICO.folder, 'Layout and typography research, collected for the redesign of the long reading view', '128 tabs'),
  W('fold', ICO.folder, 'Layout', '9 tabs'),
  W('fold', ICO.folder, '\u30ec\u30a4\u30a2\u30a6\u30c8\u8cc7\u6599 layout', '14 tabs'),
  W('ext', ICO.puzzle, 'Layout Inspector Pro with Grid, Flexbox and Baseline Overlays', 'Draws grid and flexbox overlays on any page, measures spacing and exports the result'),
  W('ext', fav('f-note', 'L'), 'Layout Notes', 'Sticky notes pinned to elements'),
  W('ext', ICO.puzzle, 'Responsive Layout Tester', 'Resize any page to common widths'),
  W('sugg', ICO.search, 'layout engine internals and how browsers compute style, layout and paint for very large documents'),
  W('sugg', ICO.search, 'layout thrashing'),
  W('sugg', ICO.search, 'layout shift score'),
  W('sugg', ICO.search, 'layoutsubviews not called'),
  W('hist', ICO.clock, 'Layout · Guide', 'example.com/guide/layout', 'Last week'),
  W('hist', ICO.clock, 'The Layout Anatomy Poster', 'posters.example.com/layout', 'Oct 28'),
  W('hist', ICO.clock, 'Layout inspector', 'tools.example.com/inspect', 'Oct 21'),
  W('hist', ICO.clock, 'Layout.md', 'git.example.com/acme/atlas/blob/main/docs/Layout.md', 'Oct 19'),
  W('hist', ICO.clock, 'Responsive layout patterns', 'patterns.example.com/responsive', 'Oct 12'),
  W('hist', ICO.clock, 'Layout · Wiki', 'wiki.example.com/layout', 'Oct 3'),
];
const LIT = q => ({ k: 'lit', ic: ICO.search, t: '\u201c' + q + '\u201d', lead: 'Search for ' });
const GO = q => ({ k: 'url', ic: ICO.go, t: q });
const STATES = {
  empty:  { q: '', top: [R.paste], g: [['Tabs', [R.lin, R.gh, R.road]], ['History', [R.mail, R.hmaps, R.hbook]]] },
  search: { q: 'git', top: [], g: [['Tabs', [R.git, R.gh]], ['Folders', [R.fold]], ['History', [R.hbook, R.cheat]], ['Extensions', [R.ext]],
          ['Search', [LIT('git'), R.s1, R.s2]]] },
  url:    { q: 'git-scm.com/book', top: [GO('git-scm.com/book')], g: [['Tabs', [R.git]], ['History', [R.hbook]], ['Search', [LIT('git-scm.com/book')]]] },
  worst:  { q: ADDR, hit: 'layout', top: [GO(ADDR)], g: [['Tabs', WORST.filter(r => r.k === 'tab')], ['Folders', WORST.filter(r => r.k === 'fold')],
          ['History', WORST.filter(r => r.k === 'hist')], ['Extensions', WORST.filter(r => r.k === 'ext')],
          ['Search', [LIT(ADDR), ...WORST.filter(r => r.k === 'sugg')]]] },
  none:   { q: 'zqxv wplk', top: [], g: [['Search', [LIT('zqxv wplk')]]] },
};
STATES.field = { q: '', top: [], g: [] };
STATES.small = STATES.worst;
STATES['small-search'] = STATES.search;
STATES.hover = { ...STATES.search, at: 3 };
/* Menu commands: title, the menus it is in, shortcut. first: the selected row (-1: none). */
const CMD = (t, u, key = '') => ({ k: 'cmd', ic: ICO.cmd, t, u, key });
const SPLIT = ['Commands', [CMD('Add Split View', 'View', '\u2303\u21e7='), CMD('Add Right Split', 'View > Split View'), CMD('Add Left Split', 'View > Split View')]];
const SPLIT_TABS = ['Tabs', [W('tab', fav('f-blog', 'K'), 'Split keyboards compared', 'keys.example.com/split')]];
const SPLIT_HIST = ['History', [W('hist', ICO.clock, 'Split a commit in two', 'git.example.com/book/split-a-commit', 'Yesterday')]];
const SPLIT_FIND = ['Search', [LIT('split'), { k: 'sugg', ic: ICO.search, t: 'split screen mac' }, { k: 'sugg', ic: ICO.search, t: 'split string python' }]];
STATES['commands-empty'] = { q: '', ph: 'Search menus or enter address', first: -1, top: [], g: [['Commands', [CMD('Clear Today Tabs', 'File', '\u21e7\u2318K'), CMD('Copy URL as Markdown', 'Edit', '\u2325\u21e7\u2318C'), CMD('New Incognito Window', 'File', '\u21e7\u2318N')]],
  ['Tabs', [R.lin, R.gh, R.road]], ['History', [R.mail, R.hmaps, R.hbook]]] };
STATES.commands = STATES['small-commands'] = { q: 'split', top: [], g: [SPLIT, SPLIT_TABS, SPLIT_HIST, SPLIT_FIND] };
STATES['newtab-commands'] = STATES['small-newtab-commands'] = { q: 'split', top: [], g: [SPLIT_TABS, SPLIT_HIST, SPLIT, SPLIT_FIND] };
STATES['newtab-only-command'] = { q: 'print', first: 1, top: [], g: [['Commands', [CMD('Print...', 'File', '\u2318P')]], ['Search', [LIT('print'), { k: 'sugg', ic: ICO.search, t: 'print shop near me' }, { k: 'sugg', ic: ICO.search, t: 'print screen on a mac' }]]] };
/* All six groups full, 18 rows: the longest list there is with commands. */
STATES['commands-long'] = { q: 'se', top: [], g: [
  ['Commands', [CMD('Separate Page from Split View', 'View'), CMD('Settings...', 'Arkt', '\u2318,'), CMD('Select All', 'Edit', '\u2318A')]],
  ['Tabs', [W('tab', fav('f-doc', 'S'), 'Sea levels, tides and cliffs: forty years of measurements along the northern shore, with maps', 'reports.example.com/sea/2026'), W('tab', fav('f-blog', 'S'), 'Sediment', 'example.org/sediment'), W('tab', fav('f-lin', 'S'), 'Second review of the reading view', 'tasks.example.com/214')]],
  ['Folders', [W('fold', ICO.folder, 'Seaside walks, tide tables and everything collected for the spring field trip of 2027', '128 tabs'), W('fold', ICO.folder, 'Sewing', '9 tabs'), W('fold', ICO.folder, 'Seminar', '14 tabs')]],
  ['History', [W('hist', ICO.clock, 'Seabirds of the coast: a guide to 140 species with calls, nests and flight pictures', 'birds.example.com/sea', 'Yesterday'), W('hist', ICO.clock, 'Seed catalogue', 'garden.example.com/seed', 'Monday'), W('hist', ICO.clock, 'Serif or sans', 'type.example.com/serif', 'Sunday')]],
  ['Extensions', [W('ext', ICO.puzzle, 'Selection Notes', 'Saves the selected text of any page with its address and a note of your own'), W('ext', ICO.puzzle, 'Session Box', 'Keeps sets of tabs'), W('ext', ICO.puzzle, 'SEO Lens', 'Shows titles and headings')]],
  ['Search', [LIT('se'), { k: 'sugg', ic: ICO.search, t: 'seasonal vegetables' }, { k: 'sugg', ic: ICO.search, t: 'sea temperature today' }]]] };
/* Right to left (#1001). rtl: the interface language is written right to left, the bar mirrors. rtl-titles: only the pages are. */
const AR = q => ({ q, top: [], g: [
  ['Tabs', [W('tab', fav('f-lin', '\u062e'), '\u062e\u0631\u064a\u0637\u0629 \u0627\u0644\u0642\u0637\u0627\u0631\u0627\u062a', 'trains.example.com/map', ''), W('tab', fav('f-doc', 'A'), 'Atlas \u062e\u0631\u064a\u0637\u0629', 'atlas.example.com', '')]],
  ['Folders', [W('fold', ICO.folder, '\u062e\u0631\u0627\u0626\u0637 \u0627\u0644\u0631\u062d\u0644\u0629', '6 tabs')]],
  ['History', [W('hist', ICO.clock, '\u062e\u0628\u0632 \u0627\u0644\u0628\u064a\u062a', 'bread.example.com/recipes/home', 'Yesterday'),
    W('hist', ICO.clock, '\u062e\u0637\u0629 \u0637\u0648\u064a\u0644\u0629 \u0644\u0631\u062d\u0644\u0629 \u0628\u0627\u0644\u0642\u0637\u0627\u0631 \u0645\u0646 \u0627\u0644\u0634\u0645\u0627\u0644 \u0625\u0644\u0649 \u0627\u0644\u062c\u0646\u0648\u0628 \u0645\u0639 \u062e\u0631\u0627\u0626\u0637 \u0648\u0635\u0648\u0631 \u0648\u0645\u0648\u0627\u0639\u064a\u062f \u0644\u0643\u0644 \u064a\u0648\u0645 \u0645\u0646 \u0623\u064a\u0627\u0645 \u0627\u0644\u0623\u0633\u0628\u0648\u0639 \u0648\u0642\u0627\u0626\u0645\u0629 \u0628\u0627\u0644\u0645\u0637\u0627\u0639\u0645 \u0648\u0627\u0644\u0641\u0646\u0627\u062f\u0642', 'travel.example.com/plan', 'Monday')]],
  ['Search', [LIT(q)]]] });
STATES.rtl = AR('\u062e'); STATES['rtl-hover'] = { ...AR('\u062e'), at: 3 }; STATES['rtl-titles'] = AR('\u062e');
STATES['rtl-commands'] = { q: 'split', top: [], g: [SPLIT, ['Search', [LIT('split')]]] };
/* The lookup: a flat list, at most 8 rows, no groups. */
const FIND = q => ({ k: 'sugg', ic: ICO.search, t: q, u: 'Search' });
STATES.lookup = { q: 'git-scm.com/book', top: [GO('git-scm.com/book'), FIND('git-scm.com/book'), R.git, R.hbook, R.cheat], g: [] };
STATES['lookup-long'] = { q: ADDR, hit: 'layout', top: [GO(ADDR), FIND(ADDR), ...WORST.filter(r => r.k === 'tab').slice(0, 3), ...WORST.filter(r => r.k === 'hist').slice(0, 3)], g: [] };

/* One row. trail(r, selected) returns the right-hand html. */
function rowHTML(r, q, sel, trail) {
  const t = r.k === 'url' || r.k === 'paste' ? esc(r.t) : hl(r.t, q);
  return `<div class="row${sel ? ' sel' : ''}"><span class="slot">${r.ic}</span><span class="t">${t}</span>` +
    (r.u && r.k !== 'url' ? `<span class="u">${esc(r.u)}</span>` : '') +
    `<span class="r">${trail(r, sel)}</span></div>`;
}
const RET = '<span class="kbd">' + ICO.ret + '</span>';
const FIELD_PH = 'Search or enter address';
const fieldText = (q, ph = FIELD_PH) => `<span class="ft">` + (q ? `<span class="qt">${esc(q)}</span><span class="caret"></span>` : `<span class="caret"></span><span class="ph">${ph}</span>`) + `</span>`;
