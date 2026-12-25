/* Rule: the bar shows at most 3 rows per group, in the order Tabs, Folders, History, Extensions, Commands, Search.
   Opened with Control or Search Menus..., Commands comes first.
   A literal row (Paste and Go, Go to a typed address) sits above the groups, no header. The Search for row
   is the first row of the Search group, not a literal row.
   The lookup has no groups, so its tab rows always say Switch to Tab.
   The selected row is the first row that is not a command; opened with Control or Search Menus..., the first row, and none
   while the field is empty (first: -1). In the state hover the pointer is on a history row, which selects it
   and shows its remove button. Selecting only changes the fill, never animates. */
const lookup = !!SIZE.desk, S = STATES[H.s || 'search'];
const VERB = { tab: 'Switch to Tab', fold: 'Show Folder', ext: 'Open Extension', hist: 'Open', sugg: 'Search', lit: '', url: 'Go', paste: 'Go' };
const CROSS = '<span class="rm"><svg viewBox="0 0 10 10"><path d="M.75 .75 9.25 9.25M9.25 .75 .75 9.25"/></svg></span>';
const key = r => r.key ? `<span class="key">${r.key}</span>` : '';
const trail = (r, sel) => r.k === 'cmd' ? key(r) + (sel ? RET : '') : sel ? (VERB[r.k] ? `<span class="verb">${VERB[r.k]}</span>` : '') + RET + (S.at ? CROSS : '') : (r.k === 'hist' ? r.w : lookup && r.k === 'tab' ? VERB.tab : '');
const count = S.top.length + S.g.reduce((n, g) => n + Math.min(3, g[1].length), 0), chosen = H.sel === 'last' ? count - 1 : S.at || S.first || 0;
let i = 0;
const row = r => {
  const sel = i++ === chosen;
  if (r.k === 'lit') return `<div class="row${sel ? ' sel' : ''}"><span class="slot">${r.ic}</span><span class="t">${r.lead}<b>${esc(r.t)}</b></span><span class="r">${trail(r, sel)}</span></div>`;
  return rowHTML(r, lookup && r.k === 'sugg' ? '' : S.hit || S.q, sel, trail);
};
const html = S.top.map(row).join('') +
  S.g.map(([name, rows]) => `<div class="grp">${name}</div>` + rows.slice(0, 3).map(row).join('')).join('');
document.getElementById('root').innerHTML = `${lookup ? '' : '<div class="scrim"></div>'}
<div class="bar"><div class="field">${lookup ? '<span class="tag">Little Arkt</span>' : ICO.search}${fieldText(S.q, S.ph)}</div>${html && `<div class="list${S.top.length ? '' : ' hd'}">${html}</div>`}</div>`;
const $ = s => document.querySelector(s), box = e => e.getBoundingClientRect(), bar = $('.bar'), list = $('.list'), field = $('.ft');

/* Right to left: the bar mirrors with the interface; a title and an address always read and truncate in their own direction. */
if (/^rtl/.test(H.s)) {
  if (H.s !== 'rtl-titles') bar.dir = 'rtl';
  document.querySelectorAll('.row .t, .row .u, .qt').forEach(e => { e.dir = 'auto'; });
  /* The caret follows the text: left of Arabic, right of Latin, whatever side the field starts on. */
  const typed = document.createElement('span'); typed.dir = /[\u0590-\u08ff]/.test(S.q) ? 'rtl' : 'ltr'; typed.style.cssText = 'display:flex;align-items:center'; typed.append(...field.childNodes); field.append(typed);
}

/* Place. The top depends only on the height, never on the results. The bar is centered on the page area when that is wide enough. */
const area = lookup ? { y: 25, h: SIZE.h - 25 - 76 } : { y: 0, h: SIZE.h }, full = lookup ? 330 : 520, w = bar.offsetWidth;
const top_ = Math.round(Math.max(48, Math.min((area.h - full) / 2, area.h / 3)));
const page = [SIZE.side ? 242 : 8, SIZE.w - 8], mid = !lookup && page[1] - page[0] >= w + 48 ? (page[0] + page[1]) / 2 : SIZE.w / 2;
bar.style.cssText = `left:${Math.round(mid - w / 2)}px;top:${area.y + top_}px;max-height:${area.h - top_ - 24}px`;

/* Secondary URL is dropped when less than 48 pt of it would remain (the native build measures the same way). */
document.querySelectorAll('.row .u').forEach(u => { if (u.clientWidth < 48) u.style.display = 'none'; });
if ($('.qt') && $('.qt').offsetWidth > field.clientWidth) field.classList.add('end');

/* A list that scrolls ends 6 below a whole row; its scroller is 4 wide in the inset of 6. */
if (list && list.scrollHeight > list.clientHeight) {
  const limit = box(list).bottom - 6, ends = [...document.querySelectorAll('.row')].map(e => box(e).bottom).filter(y => y <= limit);
  bar.style.maxHeight = ends.at(-1) + 6 - box(bar).top + 'px';
  const sb = document.createElement('i');
  sb.className = 'sb'; sb.style.top = (list.offsetTop + 7) + 'px'; sb.style.height = (list.clientHeight * list.clientHeight / list.scrollHeight - 12) + 'px';
  bar.appendChild(sb);
}
