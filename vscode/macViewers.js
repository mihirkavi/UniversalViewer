// Mac File Viewers: read-only custom editors for files VS Code can't show.
// Conversions use built-in macOS tools only (qlmanage, sips, afconvert,
// avconvert, sqlite3, unzip). Output is cached in the extension's global
// storage, keyed by path + size + mtime. Source files are never modified.
'use strict';

const vscode = require('vscode');
const { execFile } = require('child_process');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

const KINDS = {
  quicklook: 'docx docm doc dotx rtf odt pages pptx pptm ppt ppsx odp key xlsx xlsm xls ods numbers mpp vsdx textclipping',
  video: 'mov m4v',
  audio: 'amr caf m4a aac aif aiff flac wma',
  image: 'heic heif tif tiff',
  sqlite: 'sqlite sqlite3 db abcddb aclcddb',
  zip: 'zip jar xpi',
  font: 'ttf otf woff woff2',
  google: 'gdoc gsheet gslides gdraw gform',
  table: 'csv tsv',
  html: 'html htm',
};
const KIND_OF = {};
for (const [kind, exts] of Object.entries(KINDS)) for (const e of exts.split(' ')) KIND_OF[e] = kind;

const GOOGLE_PATHS = {
  gdoc: 'document', gsheet: 'spreadsheets', gslides: 'presentation', gdraw: 'drawings', gform: 'forms',
};

const LOOK = fs.readFileSync(path.join(__dirname, 'look.css'), 'utf8');
const BAR_CSS = `.bar { position: sticky; top: 0; z-index: 2147483647; display: flex; gap: 10px; align-items: center; height: 52px; padding: 0 20px; margin: 0; box-sizing: border-box;
    font: 13px/1.4 var(--sans); color: var(--text); background: var(--bg); border-bottom: 1px solid var(--rule); }
  .bar .name { font-size: 15px; font-weight: 600; letter-spacing: -.015em; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .bar .meta { color: var(--quiet); white-space: nowrap; }
  .bar .spacer { flex: 1; }`;

// The same bar for use inside another document: every rule is scoped, so the document itself keeps its own look.
const FV_CSS = `.fv-bar { --bg: #fff; --text: #1d1d1f; --quiet: #6e6e73; --rule: #d2d2d7; --chip: #e8e8ed; --sans: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif; text-align: left; letter-spacing: normal; }
  body.vscode-dark .fv-bar { --bg: #161617; --text: #f5f5f7; --quiet: #a1a1a6; --rule: #3a3a3c; --chip: #2c2c2e; }
  ${BAR_CSS.replaceAll('.bar', '.fv-bar')}
  .fv-bar { margin-bottom: 12px; }
  .fv-bar button { font: 500 13px/1 var(--sans); color: var(--text); background: var(--chip); border: 0; padding: 8px 14px; border-radius: 999px; cursor: pointer; }`;

let cacheRoot;

function run(cmd, args, timeout = 120000) {
  return new Promise((resolve, reject) => {
    execFile(cmd, args, { timeout, maxBuffer: 256 * 1024 * 1024 }, (err, stdout, stderr) => {
      if (err) reject(new Error(`${path.basename(cmd)} failed: ${(stderr || err.message).toString().trim().slice(0, 400)}`));
      else resolve(stdout.toString());
    });
  });
}

function cacheDir(file) {
  const st = fs.statSync(file);
  const key = crypto.createHash('sha1').update(`${file}|${st.size}|${st.mtimeMs}`).digest('hex').slice(0, 20);
  const dir = path.join(cacheRoot, key);
  fs.mkdirSync(dir, { recursive: true });
  return dir;
}

function esc(s) {
  return String(s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

function nonce() {
  return crypto.randomBytes(16).toString('base64');
}

function page(panel, title, body, { script = '', extraCss = '' } = {}) {
  const n = nonce();
  const csp = [
    "default-src 'none'",
    `img-src ${panel.webview.cspSource} data:`,
    `media-src ${panel.webview.cspSource}`,
    `font-src ${panel.webview.cspSource}`,
    `frame-src ${panel.webview.cspSource}`,
    `style-src ${panel.webview.cspSource} 'unsafe-inline'`,
    `script-src 'nonce-${n}'`,
  ].join('; ');
  return `<!DOCTYPE html><html><head><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="${csp}">
<title>${esc(title)}</title>
<style>
  ${LOOK}
  html, body { height: 100%; }
  ${BAR_CSS}
  .meta { color: var(--quiet); }
  .wrap { padding: 28px 32px 80px; }
  .center { display: flex; align-items: center; justify-content: center; min-height: calc(100% - 52px); padding: 32px; box-sizing: border-box; }
  .msg { max-width: 860px; font-size: 17px; line-height: 1.6; }
  .err { color: var(--vscode-errorForeground); }
  img.full { max-width: 100%; max-height: calc(100vh - 116px); object-fit: contain; border-radius: 8px; }
  video { max-width: 100%; max-height: calc(100vh - 116px); border-radius: 14px; }
  table { width: 100%; border-collapse: collapse; font-size: 14px; line-height: 1.4; font-variant-numeric: tabular-nums; }
  th, td { border-bottom: 1px solid var(--rule); padding: 10px 24px 10px 0; text-align: left; vertical-align: top; white-space: pre; max-width: 480px; overflow: hidden; text-overflow: ellipsis; }
  th { position: sticky; top: 52px; background: var(--bg); color: var(--quiet); font-size: 12px; font-weight: 700; letter-spacing: .02em; border-bottom: 0; box-shadow: inset 0 -2px var(--heavy); }
  th.num, td.num { text-align: right; }
  td i { color: var(--quiet); }
  pre { font: 13px/1.65 var(--mono); letter-spacing: 0; background: var(--surface); border-radius: 14px; padding: 20px 24px; overflow-x: auto; }
  select { font: 13px/1 var(--sans); color: var(--text); background: var(--surface); border: 1px solid var(--rule); border-radius: 8px; padding: 7px 10px; }
  ${extraCss}
</style></head><body>${body}
<script nonce="${n}">const vscodeApi = acquireVsCodeApi(); ${script}</script>
</body></html>`;
}

function bar(file, extra = '', meta = '') {
  return `<div class="bar"><span class="name">${esc(path.basename(file))}</span><span class="meta">${esc(meta)}</span><span class="spacer"></span>${extra}
<button class="secondary" data-cmd="reveal">Reveal in Finder</button><button class="secondary" data-cmd="external">Open in default app</button></div>`;
}

const BAR_SCRIPT = `document.addEventListener('click', (e) => {
  const b = e.target.closest('[data-cmd]'); if (b) vscodeApi.postMessage({ cmd: b.dataset.cmd, arg: b.dataset.arg });
});`;

function message(panel, file, html, isError = false) {
  panel.webview.html = page(panel, path.basename(file),
    `${bar(file)}<div class="center"><div class="msg ${isError ? 'err' : ''}">${html}</div></div>`, { script: BAR_SCRIPT });
}

// ---------- Renderers ----------

async function renderQuickLook(panel, file) {
  // Some ".xls"/".doc" files are really HTML exports: show them as documents.
  const fd = fs.openSync(file, 'r'); const buf = Buffer.alloc(2048); const n = fs.readSync(fd, buf, 0, 2048, 0); fs.closeSync(fd);
  if (/^\s*<(!doctype html|html|meta|table)/i.test(buf.slice(0, n).toString('utf8').replace(/^\uFEFF/, ''))) {
    panel.webview.html = embedDocument(panel, file, fs.readFileSync(file, 'utf8'), path.dirname(file), 'HTML export, read-only', false);
    return;
  }
  const out = cacheDir(file);
  const findPreview = () => {
    for (const d of fs.readdirSync(out)) {
      if (!d.endsWith('.qlpreview')) continue;
      const dir = path.join(out, d);
      const p = fs.readdirSync(dir).find((f) => /^Preview\./i.test(f));
      if (p) return path.join(dir, p);
    }
    return null;
  };
  let preview = findPreview();
  if (!preview) {
    await run('/usr/bin/qlmanage', ['-p', '-o', out, file]);
    preview = findPreview();
  }
  if (!preview) {
    // iWork files carry their own preview image.
    if (/\.(pages|numbers|key)$/i.test(file)) {
      try {
        await run('/usr/bin/unzip', ['-o', '-j', file, 'preview.jpg', '-d', out]);
        return renderImageFile(panel, file, path.join(out, 'preview.jpg'), 'first page only (Quick Look had no preview)');
      } catch { /* fall through */ }
    }
    // Last resort: LibreOffice, if installed, converts to PDF.
    const soffice = ['/opt/homebrew/bin/soffice', '/Applications/LibreOffice.app/Contents/MacOS/soffice'].find((p) => fs.existsSync(p));
    if (soffice) {
      const pdf = path.join(out, path.basename(file).replace(/\.[^.]+$/, '') + '.pdf');
      if (!fs.existsSync(pdf)) {
        try { await run(soffice, ['--headless', '--convert-to', 'pdf', '--outdir', out, file], 180000); } catch { /* reported below */ }
      }
      if (fs.existsSync(pdf)) {
        await vscode.commands.executeCommand('vscode.openWith', vscode.Uri.file(pdf), 'pdf.preview', panel.viewColumn);
        panel.dispose();
        return;
      }
    }
    return message(panel, file, 'Neither macOS Quick Look nor LibreOffice can preview this file type. Use "Open in default app".', true);
  }
  let ext = path.extname(preview).toLowerCase();
  // Quick Look renders some types (RTF, plain Word) natively and only returns a
  // link; convert those to HTML with textutil instead.
  if (ext === '.url' && /\.(rtf|rtfd|doc|docx|docm|dotx|odt|wordml|webarchive)$/i.test(file)) {
    preview = path.join(out, 'textutil.html');
    if (!fs.existsSync(preview)) await run('/usr/bin/textutil', ['-convert', 'html', '-output', preview, file]);
    ext = '.html';
  }
  if (ext === '.html' || ext === '.htm') {
    panel.webview.html = embedDocument(panel, file, fs.readFileSync(preview, 'utf8'), path.dirname(preview), 'Quick Look preview, read-only', false);
    return;
  }
  if (ext === '.pdf') {
    await vscode.commands.executeCommand('vscode.openWith', vscode.Uri.file(preview), 'pdf.preview', panel.viewColumn);
    panel.dispose();
    return;
  }
  if (['.png', '.jpg', '.jpeg', '.gif'].includes(ext)) return renderImageFile(panel, file, preview, 'Quick Look preview');
  if (['.tif', '.tiff'].includes(ext)) {
    const png = path.join(out, 'preview.png');
    await run('/usr/bin/sips', ['-s', 'format', 'png', preview, '--out', png]);
    return renderImageFile(panel, file, png, 'Quick Look preview');
  }
  if (['.txt', '.rtf'].includes(ext)) {
    const txt = ext === '.rtf' ? await run('/usr/bin/textutil', ['-convert', 'txt', '-stdout', preview]) : fs.readFileSync(preview, 'utf8');
    return message(panel, file, `<pre>${esc(txt)}</pre>`);
  }
  return message(panel, file, `Quick Look produced a ${esc(ext)} preview, which this viewer can't show.`, true);
}

function renderImageFile(panel, file, img, meta = '') {
  const src = panel.webview.asWebviewUri(vscode.Uri.file(img));
  panel.webview.html = page(panel, path.basename(file),
    `${bar(file, '', meta)}<div class="center"><img class="full" src="${src}"></div>`, { script: BAR_SCRIPT });
}

async function renderImage(panel, file) {
  const png = path.join(cacheDir(file), 'image.png');
  if (!fs.existsSync(png)) await run('/usr/bin/sips', ['-s', 'format', 'png', file, '--out', png]);
  renderImageFile(panel, file, png);
}

// Play the original; if Chromium can't decode it, convert once with macOS tools.
function renderMedia(panel, file, kind) {
  const src = panel.webview.asWebviewUri(vscode.Uri.file(file));
  const tag = kind === 'video' ? 'video' : 'audio';
  panel.webview.html = page(panel, path.basename(file),
    `${bar(file)}<div class="center"><div style="text-align:center">
<${tag} id="m" controls autoplay src="${src}"></${tag}><p id="s" class="meta"></p></div></div>`,
    {
      script: `${BAR_SCRIPT}
const m = document.getElementById('m'), s = document.getElementById('s');
let converted = false;
m.addEventListener('error', () => {
  if (converted) { s.textContent = 'This file can\\'t be played here, even after conversion.'; return; }
  s.textContent = 'Converting to a playable format…';
  vscodeApi.postMessage({ cmd: 'convertMedia' });
});
window.addEventListener('message', (e) => {
  const d = e.data;
  if (d.type === 'converted') { converted = true; s.textContent = 'Playing a converted copy.'; m.src = d.src; m.play(); }
  if (d.type === 'convertFailed') { s.textContent = d.error; s.className = 'err'; }
});`,
    });
  return async () => {
    const dir = cacheDir(file);
    if (kind === 'video') {
      const out = path.join(dir, 'video.mp4');
      if (!fs.existsSync(out)) await run('/usr/bin/avconvert', ['-p', 'PresetHighestQuality', '-s', file, '-o', out], 600000);
      return out;
    }
    const out = path.join(dir, 'audio.m4a');
    if (!fs.existsSync(out)) {
      try {
        await run('/usr/bin/afconvert', ['-f', 'm4af', '-d', 'aac', file, out], 600000);
      } catch (e) {
        if (/\.wma$/i.test(file)) throw new Error('Windows Media Audio (.wma) needs ffmpeg, which isn\'t installed. Install it with "brew install ffmpeg" or use "Open in default app".');
        throw e;
      }
    }
    return out;
  };
}

async function renderSqlite(panel, file) {
  const q = async (sql) => JSON.parse((await run('/usr/bin/sqlite3', ['-readonly', '-json', file, sql])) || '[]');
  const tables = await q("select name, type from sqlite_master where type in ('table','view') and name not like 'sqlite_%' order by name");
  const opts = tables.map((t) => `<option value="${esc(t.name)}">${esc(t.name)}${t.type === 'view' ? ' (view)' : ''}</option>`).join('');
  panel.webview.html = page(panel, path.basename(file),
    `${bar(file, `<select id="t">${opts}</select><span id="c" class="meta"></span>`, `SQLite, ${tables.length} tables, read-only`)}<div class="wrap" id="out"></div>`,
    {
      script: `${BAR_SCRIPT}
const sel = document.getElementById('t'), out = document.getElementById('out'), c = document.getElementById('c');
const esc = (s) => String(s).replace(/[&<>]/g, (x) => ({'&':'&amp;','<':'&lt;','>':'&gt;'}[x]));
const load = () => { out.textContent = 'Loading…'; vscodeApi.postMessage({ cmd: 'table', arg: sel.value }); };
sel.addEventListener('change', load);
window.addEventListener('message', (e) => {
  const d = e.data; if (d.type !== 'rows') return;
  if (d.error) { out.innerHTML = '<p class="err">' + esc(d.error) + '</p>'; return; }
  c.textContent = d.count + ' rows' + (d.count > d.rows.length ? ', showing first ' + d.rows.length : '');
  const cols = d.rows.length ? Object.keys(d.rows[0]) : [];
  out.innerHTML = '<table><thead><tr>' + cols.map((k) => '<th' + (typeof d.rows[0][k] === 'number' ? ' class="num"' : '') + '>' + esc(k) + '</th>').join('') + '</tr></thead><tbody>' +
    d.rows.map((r) => '<tr>' + cols.map((k) => { const v = r[k]; return '<td' + (typeof v === 'number' ? ' class="num"' : '') + '>' + (v === null ? '<i>NULL</i>' : esc(v)) + '</td>'; }).join('') + '</tr>').join('') + '</tbody></table>';
});
if (sel.value) load(); else out.textContent = 'No tables.';`,
    });
  return async (name) => {
    const id = `"${String(name).replace(/"/g, '""')}"`;
    const [{ n }] = await q(`select count(*) as n from ${id}`);
    const rows = await q(`select * from ${id} limit 1000`);
    return { count: n, rows };
  };
}

async function renderZip(panel, file) {
  const list = await run('/usr/bin/unzip', ['-l', file]);
  message(panel, file, `<pre>${esc(list)}</pre>`);
}

function renderFont(panel, file) {
  const src = panel.webview.asWebviewUri(vscode.Uri.file(file));
  const sample = 'The quick brown fox jumps over the lazy dog 0123456789';
  const sizes = [12, 16, 24, 36, 48, 72];
  panel.webview.html = page(panel, path.basename(file),
    `${bar(file)}<div class="wrap" style="font-family: preview">
<div style="font-size:20px; margin-bottom:16px">ABCDEFGHIJKLMNOPQRSTUVWXYZ<br>abcdefghijklmnopqrstuvwxyz<br>0123456789 !@#$%^&amp;*()[]{}.,;:?</div>
${sizes.map((s) => `<div style="font-size:${s}px; white-space:nowrap; overflow:hidden; text-overflow:ellipsis"><span class="meta" style="font-family:var(--sans);font-size:12px">${s}px</span> ${sample}</div>`).join('')}
</div>`, { script: BAR_SCRIPT, extraCss: `@font-face { font-family: preview; src: url("${src}"); }` });
}

function renderGoogle(panel, file) {
  let data = {};
  try { data = JSON.parse(fs.readFileSync(file, 'utf8')); } catch { /* shown below */ }
  const ext = path.extname(file).slice(1).toLowerCase();
  let url = data.url;
  if (!url && data.doc_id) {
    url = `https://docs.google.com/${GOOGLE_PATHS[ext] || 'document'}/d/${encodeURIComponent(data.doc_id)}/edit`;
    if (data.resource_key) url += `?resourcekey=${encodeURIComponent(data.resource_key)}`;
  }
  if (!url) return message(panel, file, 'This Google Drive shortcut has no document link.', true);
  message(panel, file, `<p>This is a Google Drive shortcut. The file itself lives in Google Drive, so it opens in your browser.</p>
<p><button data-cmd="openUrl" data-arg="${esc(url)}">Open in Google Drive</button></p>
${data.email ? `<p class="meta">Account: ${esc(data.email)}</p>` : ''}`);
}

function parseDelimited(text, delim) {
  const rows = []; let row = []; let field = ''; let q = false;
  for (let i = 0; i < text.length; i++) {
    const ch = text[i];
    if (q) {
      if (ch === '"') { if (text[i + 1] === '"') { field += '"'; i++; } else q = false; } else field += ch;
    } else if (ch === '"') q = true;
    else if (ch === delim) { row.push(field); field = ''; }
    else if (ch === '\n' || ch === '\r') {
      if (ch === '\r' && text[i + 1] === '\n') i++;
      row.push(field); rows.push(row); row = []; field = '';
    } else field += ch;
  }
  if (field !== '' || row.length) { row.push(field); rows.push(row); }
  return rows;
}

function renderTable(panel, file) {
  const text = fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, '');
  const rows = parseDelimited(text, /\.tsv$/i.test(file) ? '\t' : ',');
  const max = 5000;
  const [head = [], ...body] = rows;
  const shown = body.slice(0, max);
  const num = (v) => v !== '' && !isNaN(Number(v.replace(/,/g, '')));
  panel.webview.html = page(panel, path.basename(file),
    `${bar(file, '', `${body.length} rows${body.length > max ? `, showing first ${max}` : ''}`)}<div class="wrap"><table>
<thead><tr>${head.map((h, i) => `<th${num(body[0]?.[i] ?? '') ? ' class="num"' : ''}>${esc(h)}</th>`).join('')}</tr></thead>
<tbody>${shown.map((r) => `<tr>${r.map((v) => `<td${num(v) ? ' class="num"' : ''}>${esc(v)}</td>`).join('')}</tr>`).join('')}</tbody></table></div>`,
    { script: BAR_SCRIPT });
}

function renderHtml(panel, file, allowScripts = false) {
  const html = fs.readFileSync(file, 'utf8');
  panel.webview.html = embedDocument(panel, file, html, path.dirname(file),
    allowScripts ? 'rendered, scripts on' : 'rendered, scripts off', !allowScripts);
}

// Show a full HTML document (Quick Look output or a local .html file) inside the
// webview: relative links resolve against its folder through <base>; its own
// scripts are blocked by the CSP unless the user allows them.
function embedDocument(panel, file, html, baseDir, meta, offerScripts) {
  const n = nonce();
  const ws = panel.webview.cspSource;
  const scriptsOn = !offerScripts && /scripts on/.test(meta);
  const csp = [
    "default-src 'none'",
    `img-src ${ws} data: https:`,
    `media-src ${ws} https:`,
    `font-src ${ws} data: https:`,
    `style-src ${ws} 'unsafe-inline' https:`,
    scriptsOn ? `script-src ${ws} 'unsafe-inline' https:` : `script-src 'nonce-${n}'`,
    scriptsOn ? `connect-src ${ws} https:` : '',
  ].filter(Boolean).join('; ');
  const base = `${panel.webview.asWebviewUri(vscode.Uri.file(baseDir))}/`;
  const head = `<meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="${csp}"><base href="${base}">
<style>
  ${FV_CSS}
  html, body { background: #fff; color: #000; }
</style>`;
  const barHtml = `<div class="fv-bar"><span class="name">${esc(path.basename(file))}</span><span class="meta">${esc(meta)}</span><span class="spacer"></span>
${offerScripts ? '<button data-cmd="scripts">Allow scripts</button>' : ''}<button data-cmd="reveal">Reveal in Finder</button><button data-cmd="external">Open in default app</button></div>`;
  const script = `<script nonce="${n}">const vscodeApi = acquireVsCodeApi(); ${BAR_SCRIPT}</script>`;
  let doc = html.replace(/<meta[^>]+http-equiv=["']?content-security-policy[^>]*>/gi, '').replace(/<base\b[^>]*>/gi, '');
  doc = /<head[^>]*>/i.test(doc) ? doc.replace(/<head[^>]*>/i, (m) => m + head) : head + doc;
  doc = /<body[^>]*>/i.test(doc) ? doc.replace(/<body[^>]*>/i, (m) => m + barHtml) : doc.replace(head, head + barHtml);
  doc = /<\/body>/i.test(doc) ? doc.replace(/<\/body>(?![\s\S]*<\/body>)/i, script + '</body>') : doc + script;
  return doc;
}

// ---------- Provider ----------

class ViewerProvider {
  constructor(forceQuickLook) { this.forceQuickLook = forceQuickLook; }

  openCustomDocument(uri) { return { uri, dispose() {} }; }

  async resolveCustomEditor(document, panel) {
    const file = document.uri.fsPath;
    const ext = path.extname(file).slice(1).toLowerCase();
    const kind = KIND_OF[ext] || 'quicklook';
    panel.webview.options = {
      enableScripts: true,
      localResourceRoots: [vscode.Uri.file(path.dirname(file)), vscode.Uri.file(cacheRoot),
        ...(vscode.workspace.workspaceFolders || []).map((f) => f.uri)],
    };
    // These viewers hand the file to converters and can run a page's own scripts, so they need a trusted workspace.
    if (!vscode.workspace.isTrusted) {
      panel.webview.html = page(panel, path.basename(file), `<div class="center"><div class="msg">This viewer is off in Restricted Mode. Trust this workspace, then open the file again.</div></div>`);
      return;
    }
    let handler = null;
    panel.webview.onDidReceiveMessage(async (m) => {
      try {
        if (m.cmd === 'scripts') renderHtml(panel, file, true);
        else if (m.cmd === 'reveal') await vscode.commands.executeCommand('revealFileInOS', document.uri);
        else if (m.cmd === 'external') await vscode.env.openExternal(document.uri);
        else if (m.cmd === 'openUrl' && /^https:\/\//.test(m.arg)) await vscode.env.openExternal(vscode.Uri.parse(m.arg));
        else if (m.cmd === 'convertMedia' && handler) {
          try {
            const out = await handler();
            panel.webview.postMessage({ type: 'converted', src: panel.webview.asWebviewUri(vscode.Uri.file(out)).toString() });
          } catch (e) { panel.webview.postMessage({ type: 'convertFailed', error: e.message }); }
        } else if (m.cmd === 'table' && handler) {
          try { panel.webview.postMessage({ type: 'rows', ...(await handler(m.arg)) }); } catch (e) { panel.webview.postMessage({ type: 'rows', error: e.message }); }
        }
      } catch (e) { vscode.window.showErrorMessage(e.message); }
    });
    message(panel, file, 'Loading preview…');
    try {
      switch (kind) {
        case 'video': case 'audio': handler = renderMedia(panel, file, kind); break;
        case 'image': await renderImage(panel, file); break;
        case 'sqlite': handler = await renderSqlite(panel, file); break;
        case 'zip': await renderZip(panel, file); break;
        case 'font': renderFont(panel, file); break;
        case 'google': renderGoogle(panel, file); break;
        case 'table': renderTable(panel, file); break;
        case 'html': renderHtml(panel, file); break;
        default: await renderQuickLook(panel, file);
      }
    } catch (e) {
      message(panel, file, esc(e.message), true);
    }
  }
}

function register(context) {
  cacheRoot = path.join(context.globalStorageUri.fsPath, 'cache');
  fs.mkdirSync(cacheRoot, { recursive: true });
  const opts = { webviewOptions: { retainContextWhenHidden: true }, supportsMultipleEditorsPerDocument: true };
  context.subscriptions.push(
    vscode.window.registerCustomEditorProvider('fileViewers.preview', new ViewerProvider(false), opts),
    vscode.window.registerCustomEditorProvider('fileViewers.option', new ViewerProvider(true), opts),
    vscode.commands.registerCommand('fileViewers.openWithQuickLook', (uri) => {
      const target = uri || vscode.window.activeTextEditor?.document.uri;
      if (target) vscode.commands.executeCommand('vscode.openWith', target, 'fileViewers.option');
    }),
  );
}

module.exports = { register, _test: { parseDelimited, KIND_OF, embedDocument, page, setCacheRoot: (d) => { cacheRoot = d; }, renderers: { renderQuickLook, renderImage, renderMedia, renderSqlite, renderZip, renderFont, renderGoogle, renderTable, renderHtml } } };
