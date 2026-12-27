// Runs inside the page. Draws whichever view the extension sends; text from a file only ever becomes text, never HTML.
const vs = acquireVsCodeApi(), $ = id => document.getElementById(id), out = $('out');
const titles = { document: 'Document', table: 'Table', tree: 'Tree', json: 'JSON' };
let now = vs.getState() || {}, onScroll = null;
const ask = (view, sheet) => vs.postMessage({ type: 'view', view, sheet });
const make = (tag, text, name) => { const e = document.createElement(tag); if (text !== undefined) e.textContent = text; if (name) e.className = name; return e; };

$('app').onclick = () => vs.postMessage({ type: 'app' });
if ($('edit')) $('edit').onclick = () => vs.postMessage({ type: 'edit' });
$('sheets').onchange = e => ask('table', +e.target.value);
addEventListener('scroll', () => onScroll && onScroll(), { passive: true });
addEventListener('resize', () => onScroll && onScroll());

/** Only the rows near the screen exist, so 50,000 rows scroll like 50. */
function table(d) {
  const height = 37, t = make('table', undefined, 'grid'), columns = ['#', ...d.columns], numeric = [true, ...d.numeric];
  const sample = d.rows.slice(0, 40), group = make('colgroup');
  let total = 0;
  columns.forEach((name, c) => {
    const longest = sample.reduce((n, r) => Math.max(n, (r[c] || '').length), name.length);
    const width = c ? Math.min(360, Math.max(96, longest * 8.2 + 36)) : Math.max(3, String((d.rows.at(-1) || [''])[0]).length) * 9 + 28;
    const col = make('col'); col.style.width = width + 'px'; total += width; group.append(col);
  });
  t.style.width = total + 'px';
  const head = make('thead'), names = make('tr'), body = make('tbody');
  columns.forEach((name, c) => { const h = make('th', name, numeric[c] ? 'num' : ''); h.title = name; names.append(h); });
  head.append(names); t.append(group, head, body); out.append(t);
  t.setAttribute('aria-rowcount', d.rows.length + 1);
  const gap = rows => { const r = make('tr', undefined, 'gap'), c = make('td'); c.colSpan = columns.length; c.style.height = rows * height + 'px'; r.append(c); return r; };
  let from = -1, to = -1;
  onScroll = () => {
    const top = Math.max(0, -body.getBoundingClientRect().top), a = Math.max(0, Math.floor(top / height) - 20) & ~1;
    const b = Math.min(d.rows.length, Math.ceil((top + innerHeight) / height) + 20);
    if (a >= from && b <= to && from >= 0 && a - from < 15 && (b === d.rows.length || to - b < 15)) return;
    from = a; to = b;
    const rows = [gap(a)];
    for (let r = a; r < b; r++) {
      const row = make('tr'); row.setAttribute('aria-rowindex', r + 2);
      for (let c = 0; c < columns.length; c++) { const text = d.rows[r][c] || '', cell = make('td', text, numeric[c] ? 'num' : ''); if (text.length > 40) cell.title = text; row.append(cell); }
      rows.push(row);
    }
    rows.push(gap(d.rows.length - b));
    body.replaceChildren(...rows);
  };
  onScroll();
}

/** Branches are filled when they are first opened. */
function tree(d) {
  const root = make('div', undefined, 'tree');
  const fill = (into, items) => into.append(...items.map(([key, words, children]) => {
    if (!children) { const p = make('p'); p.append(make('b', key), make('span', words)); return p; }
    const e = make('details'), s = make('summary'), inside = make('div');
    s.append(make('b', key), make('span', words)); e.append(s, inside);
    e.addEventListener('toggle', () => { if (e.open && !inside.firstChild) fill(inside, children); });
    return e;
  }));
  fill(root, d.tree);
  out.append(root);
  let room = 24 - d.tree.length;
  for (const [i, item] of d.tree.entries()) if (item[2] && ((room -= item[2].length) >= 0 || d.tree.length === 1)) root.children[i].open = true;
}

function json(d) {
  const pre = make('pre');
  if (d.text.length > 300000) pre.textContent = d.text; // colour would slow it down
  else {
    let at = 0;
    for (const m of d.text.matchAll(/("(?:[^"\\]|\\.)*")(\s*:)?|\b(true|false|null)\b|-?\d[\d.eE+-]*/g)) {
      pre.append(d.text.slice(at, m.index), make('span', m[1] || m[0], m[1] ? (m[2] ? 'k' : 's') : m[3] ? 'w' : 'n'), m[2] || '');
      at = m.index + m[0].length;
    }
    pre.append(d.text.slice(at));
  }
  out.append(pre);
}

/** VS Code's own Markdown engine made this HTML; the page's policy blocks scripts, styles and loading in it. */
function documentPage(d) {
  const page = make('div', undefined, 'page'), parsed = new DOMParser().parseFromString(d.html, 'text/html');
  parsed.querySelectorAll('script,style,link,meta,base,iframe,object,embed,form').forEach(e => e.remove());
  parsed.querySelectorAll('[style]').forEach(e => { if (/right/.test(e.getAttribute('style'))) e.dataset.align = 'right'; e.removeAttribute('style'); });
  parsed.querySelectorAll('img').forEach(e => e.replaceWith('[Picture: ' + (e.alt || 'no description') + ']'));
  page.append(...parsed.body.childNodes);
  out.append(page);
}

addEventListener('message', ({ data: d }) => {
  if (d.changed) { now.keep = scrollY; return ask(now.view, now.sheet); }
  onScroll = null;
  out.replaceChildren();
  if (d.error) { $('notes').textContent = d.error; return; }
  const keep = now.keep || 0;
  now = { view: d.view, sheet: d.sheet };
  vs.setState(now);
  $('views').replaceChildren(...Object.keys(titles).map(v => {
    const b = make('button', titles[v]);
    b.setAttribute('aria-pressed', v === d.view);
    b.disabled = !d.views.includes(v);
    if (b.disabled) b.title = 'There is no table in this file';
    b.onclick = () => ask(v, d.sheet);
    return b;
  }));
  $('sheets').hidden = d.view !== 'table' || d.sheets.length < 2;
  $('sheets').replaceChildren(...d.sheets.map((name, i) => { const o = make('option', name); o.value = i; o.selected = i === d.sheet; return o; }));
  $('notes').textContent = [...(d.view === 'table' ? [d.total.toLocaleString() + (d.total === 1 ? ' row' : ' rows')] : []), ...d.notes].join('  ·  ') || d.type;
  ({ table, tree, json, document: documentPage })[d.view](d);
  scrollTo(0, keep);
  if (onScroll) onScroll();
});
ask(now.view, now.sheet);
