// Universal Viewer for VS Code. Asks the bundled `uview` tool what a file really is, then uses the best
// viewer VS Code has for it. Anything without one gets a paged hex view. It never writes to a file.
const vscode = require('vscode');
const fs = require('fs/promises');
const { readFileSync } = require('fs');
const path = require('path');
const crypto = require('crypto');
const { execFile } = require('child_process');

const APP_ID = 'com.mihirkavishwar.universalviewer';
const PAGE = 16 * 1024;
const CLIENT = readFileSync(path.join(__dirname, 'view.client.js'), 'utf8');
const LOOK = readFileSync(path.join(__dirname, 'look.css'), 'utf8');
const MAC_VIEWER = 'mihirkavishwar.file-viewers';
const BUILT_IN_IMAGES = new Set(['.png', '.jpg', '.jpeg', '.jpe', '.gif', '.bmp', '.ico', '.webp', '.avif']);

const run = (file, args, encoding = 'utf8') => new Promise((resolve, reject) =>
  execFile(file, args, { timeout: 15000, maxBuffer: 1 << 26, encoding }, (error, stdout, stderr) =>
    stdout.length ? resolve(stdout) : reject(new Error(String(stderr).trim() || error?.message || 'Nothing was returned'))));

async function identify(extensionPath, file) {
  const line = JSON.parse(await run(tool(extensionPath), [file]));
  if (!line.identity) throw new Error(line.error || 'The file could not be read');
  return line.identity;
}

const tool = extensionPath => path.join(extensionPath, 'bin', 'uview');
/** One view of an Excel, CSV, TSV, JSON or Markdown file, as data. Rejects for any other file. */
const viewData = async (extensionPath, file, view, sheet) => JSON.parse(await run(tool(extensionPath),
  ['view', file, ...(view ? ['--view', view] : []), ...(Number.isInteger(sheet) ? ['--sheet', String(sheet)] : [])]));
const pdfSizes = async (extensionPath, file) => JSON.parse(await run(tool(extensionPath), ['pages', file]));
const pdfPage = (extensionPath, file, number, width) => run(tool(extensionPath), ['render', file, String(number), String(width)], 'buffer');

/** File endings Mac File Viewers registers for, read from its manifest so the list is never copied here. */
function macViewerHandles(file) {
  const extension = vscode.extensions.getExtension(MAC_VIEWER);
  const editor = extension?.packageJSON.contributes.customEditors.find(e => e.viewType === 'fileViewers.preview');
  const endings = (editor?.selector ?? []).flatMap(s => s.filenamePattern.match(/\{(.*)\}/)?.[1].split(',') ?? []);
  return endings.map(e => e.toLowerCase()).includes(path.extname(file).slice(1).toLowerCase());
}

/** The VS Code editor to hand over to, or null to show the file here. */
function editorFor(identity, file) {
  const ending = path.extname(file).toLowerCase();
  if (identity.mediaType === 'text/markdown') return 'vscode.markdown.preview.editor';
  if (identity.kind === 'table' && vscode.extensions.getExtension(MAC_VIEWER)) return 'fileViewers.option';
  if (identity.kind === 'text' || identity.kind === 'table') return 'default';
  if (identity.nameMismatch) return null; // other viewers trust the name, which is wrong
  if (identity.kind === 'image' && BUILT_IN_IMAGES.has(ending)) return 'imagePreview.previewEditor';
  if (ending === '.svg') return 'default';
  if (identity.mediaType.endsWith('spreadsheetml.sheet') && vscode.extensions.getExtension(MAC_VIEWER)) return 'fileViewers.option'; // unreadable here
  return macViewerHandles(file) ? 'fileViewers.preview' : null;
}

function hexRows(buffer, start) {
  const rows = [];
  for (let i = 0; i < buffer.length; i += 16) {
    const bytes = [...buffer.subarray(i, i + 16)];
    const hex = bytes.map((b, n) => (n === 8 ? ' ' : '') + b.toString(16).padStart(2, '0')).join(' ').padEnd(48);
    const text = bytes.map(b => (b >= 32 && b < 127 ? String.fromCharCode(b) : '.')).join('');
    rows.push(`${(start + i).toString(16).padStart(8, '0')}  ${hex}  ${text}`);
  }
  return rows.join('\n');
}

async function readPage(file, offset) {
  const handle = await fs.open(file, 'r');
  try {
    const { size } = await handle.stat();
    const last = Math.max(0, Math.floor((size - 1) / PAGE) * PAGE);
    const wanted = Number.isFinite(offset) ? offset : 0;
    const start = Math.min(last, Math.max(0, Math.floor(wanted / PAGE) * PAGE));
    const { buffer, bytesRead } = await handle.read(Buffer.alloc(PAGE), 0, PAGE, start);
    return { text: hexRows(buffer.subarray(0, bytesRead), start), start, last, size };
  } finally { await handle.close(); }
}

const escape = s => String(s).replace(/[&<>"']/g, c => `&#${c.charCodeAt(0)};`);

function page(webview, identity, name) {
  const nonce = crypto.randomBytes(16).toString('hex');
  const warning = identity.nameMismatch ? '<p role="alert">⚠︎ The file name says a different type.</p>' : '';
  return `<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>Universal Viewer</title>
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'nonce-${nonce}'; script-src 'nonce-${nonce}'">
<style nonce="${nonce}">
${LOOK}
main{max-width:860px;margin:0 auto;padding:48px 32px 96px}
h1{font-size:34px;line-height:1.1;font-weight:700;letter-spacing:-.03em;margin:0 0 10px;overflow-wrap:anywhere}
p{margin:0 0 20px;color:var(--quiet)}
nav{position:sticky;top:0;display:flex;gap:8px;align-items:center;flex-wrap:wrap;padding:14px 0;background:var(--bg);border-top:2px solid var(--heavy)}
label{color:var(--quiet);font-size:13px;margin-left:auto}input{width:8em;margin-left:6px;font-family:var(--mono)}
pre{font:13px/1.65 var(--mono);letter-spacing:0;background:var(--surface);border-radius:14px;padding:20px 24px;margin:8px 0 0;overflow-x:auto}
</style></head><body><main><h1>${escape(name)}</h1>
<p>${escape(identity.typeName)} · ${escape(identity.mediaType)} · ${identity.size.toLocaleString('en-US')} bytes · <span id="at"></span></p>${warning}
<nav><button id="prev">Previous</button><button id="next">Next</button><button id="app">Open in Universal Viewer App</button>
<label>Go to offset (hex) <input id="go" spellcheck="false"></label></nav><pre id="hex" tabindex="0"></pre></main>
<script nonce="${nonce}">
const vs=acquireVsCodeApi(),$=id=>document.getElementById(id);let p={start:0,last:0};
const ask=offset=>vs.postMessage({type:'page',offset});
$('app').onclick=()=>vs.postMessage({type:'app'});
$('prev').onclick=()=>ask(p.start-${PAGE});$('next').onclick=()=>ask(p.start+${PAGE});
$('go').onkeydown=e=>{if(e.key==='Enter'){const n=parseInt(e.target.value,16);if(!Number.isNaN(n))ask(n)}};
addEventListener('message',e=>{p=e.data;$('hex').textContent=p.error||p.text;$('prev').disabled=!(p.start>0);$('next').disabled=!(p.start<p.last);
$('at').textContent=p.error?'':'page '+(p.start/${PAGE}+1).toLocaleString()+' of '+(p.last/${PAGE}+1).toLocaleString();scrollTo(0,0)});
ask(0);
</script></body></html>`;
}

/** The same content as a document, table, tree or JSON. */
function viewHtml(name, isText) {
  const nonce = crypto.randomBytes(16).toString('hex');
  return `<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>Universal Viewer</title>
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'nonce-${nonce}'; script-src 'nonce-${nonce}'">
<style nonce="${nonce}">
${LOOK}
.bar{position:sticky;top:0;left:0;z-index:3;display:flex;gap:10px;align-items:center;height:52px;box-sizing:border-box;padding:0 20px;background:var(--bg);border-bottom:1px solid var(--rule);width:100vw;max-width:100%}
.bar b{font-weight:600;letter-spacing:-.015em;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;min-width:60px}
.bar .space{flex:1}.bar button{white-space:nowrap}
.views{display:flex;background:var(--chip);border-radius:999px;padding:2px}
.views button{background:none;padding:7px 13px}.views button[aria-pressed=true]{background:var(--bg);box-shadow:0 1px 3px rgba(0,0,0,.18)}
select{font:13px/1 var(--sans);color:var(--text);background:var(--surface);border:1px solid var(--rule);border-radius:8px;padding:7px 10px;max-width:200px}
select:focus-visible,summary:focus-visible{outline:2px solid var(--link);outline-offset:2px}
#notes{color:var(--quiet);font-size:13px;margin:0;padding:10px 32px 0;position:sticky;left:0;width:calc(100vw - 80px)}
#out{padding:12px 32px 80px}
.grid{border-collapse:separate;border-spacing:0;table-layout:fixed;font-size:14px;font-variant-numeric:tabular-nums}
.grid th{position:sticky;top:52px;z-index:2;background:var(--bg);color:var(--quiet);font-size:12px;font-weight:700;text-align:left;height:38px;box-shadow:inset 0 -2px var(--heavy)}
.grid th,.grid td{box-sizing:border-box;padding:0 12px 0 0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.grid td{height:37px;border-bottom:1px solid var(--rule)}.grid .num{text-align:right;padding-right:24px}.grid td:first-child{color:var(--quiet)}
.grid tr.gap td{height:auto;border:0;padding:0}
.tree{font-size:14px;max-width:1100px}.tree details>div{padding-left:20px}
.tree summary,.tree p{display:flex;gap:18px;margin:0;padding:7px 0;border-bottom:1px solid var(--rule);color:var(--text);list-style:none}
.tree summary{cursor:pointer}.tree summary::before{content:'›';width:8px;color:var(--quiet);transition:transform .12s}.tree details[open]>summary::before{transform:rotate(90deg)}
.tree p{padding-left:26px}.tree b{font-weight:500;flex:0 0 260px;overflow-wrap:anywhere}.tree span{overflow-wrap:anywhere;white-space:pre-wrap;min-width:0}.tree summary span{color:var(--quiet)}
pre{font:13.5px/1.65 var(--mono);letter-spacing:0;white-space:pre-wrap;overflow-wrap:anywhere;margin:8px 0}
pre .k{color:#7a4a00}pre .s{color:#b4231a}pre .n{color:#1c4fd6}pre .w{color:#9b2393}
.vscode-dark pre .k{color:#e5b567}.vscode-dark pre .s{color:#ff8a7a}.vscode-dark pre .n{color:#8fb4ff}.vscode-dark pre .w{color:#ff7ab8}
.page{max-width:900px;margin:0 auto;font-size:17px;line-height:1.62;padding-top:28px}
.page h1{font-size:44px;line-height:1.08;letter-spacing:-.035em;margin:0 0 24px}.page h2{font-size:30px;line-height:1.15;letter-spacing:-.025em;margin:56px 0 18px;padding-top:20px;border-top:2px solid var(--heavy)}
.page h3{font-size:22px;letter-spacing:-.018em;margin:36px 0 12px}.page a{color:var(--link);text-decoration:none}
.page table{width:100%;border-collapse:collapse;font-size:15px;line-height:1.45;margin:0 0 20px;font-variant-numeric:tabular-nums}
.page th,.page td{border-bottom:1px solid var(--rule);padding:12px 16px 12px 0;text-align:left;vertical-align:top}
.page th{font-size:11.5px;letter-spacing:.08em;text-transform:uppercase;color:var(--quiet);border-bottom:2px solid var(--heavy)}
.page [data-align=right]{text-align:right}.page blockquote{margin:24px 0;padding:2px 0 2px 22px;border-left:3px solid var(--heavy)}
.page pre{background:var(--surface);border-radius:14px;padding:20px 24px;margin:24px 0}.page code{font-family:var(--mono);font-size:.84em}.page pre code{font-size:inherit}
.page :not(pre)>code{background:var(--surface);border-radius:6px;padding:.14em .42em}.page hr{border:0;height:1px;background:var(--rule);margin:48px 0}
</style></head><body><nav class="bar" aria-label="View"><b>${escape(name)}</b><span class="views" id="views"></span><select id="sheets" aria-label="Sheet" hidden></select><span class="space"></span>
${isText ? '<button id="edit">Edit as Text</button>' : ''}<button id="app">Open in App</button></nav><p id="notes" role="status">Opening…</p><main id="out"></main>
<script nonce="${nonce}">${CLIENT}</script></body></html>`;
}

async function showViews(extensionPath, uri, panel, identity) {
  const file = uri.fsPath, first = await viewData(extensionPath, file); // rejects when the file has no other views
  let opening = first, latest = 0;
  const send = async (view, sheet) => {
    const turn = ++latest;
    let data;
    try {
      data = opening && !view ? opening : await viewData(extensionPath, file, view, sheet);
      if (data.view === 'document') data.html = await vscode.commands.executeCommand('markdown.api.render', data.text);
    } catch (error) { data = { error: error.message }; }
    opening = null;
    if (turn === latest) panel.webview.postMessage(data); // a slower, older answer must not replace a newer one
  };
  // Show changes as they are saved, by a person or an agent.
  const watcher = vscode.workspace.createFileSystemWatcher(new vscode.RelativePattern(vscode.Uri.file(path.dirname(file)), '*'));
  let later;
  const changed = changedUri => {
    if (changedUri.fsPath !== file) return;
    clearTimeout(later);
    later = setTimeout(() => panel.webview.postMessage({ changed: true }), 200);
  };
  watcher.onDidChange(changed); watcher.onDidCreate(changed);
  panel.onDidDispose(() => { clearTimeout(later); watcher.dispose(); latest = Infinity; });
  panel.webview.options = { enableScripts: true, localResourceRoots: [] };
  panel.webview.onDidReceiveMessage(m => {
    if (m.type === 'app') return openInApp(uri);
    if (m.type === 'edit') return vscode.commands.executeCommand('vscode.openWith', uri, 'default', panel.viewColumn);
    if (m.type === 'view') return send(['document', 'table', 'tree', 'json'].includes(m.view) ? m.view : undefined, m.sheet);
  });
  panel.webview.html = viewHtml(path.basename(file), identity.kind !== 'document');
}

/** PDF pages as pictures, drawn by macOS only when they scroll into view. */
function pdfHtml(sizes, identity) {
  const nonce = crypto.randomBytes(16).toString('hex');
  return `<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>PDF</title>
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'nonce-${nonce}'; script-src 'nonce-${nonce}'">
<style nonce="${nonce}">
${LOOK}
body{background:var(--surface)}
nav{position:sticky;top:0;z-index:1;display:flex;gap:10px;align-items:center;flex-wrap:wrap;padding:10px 20px;background:var(--bg);border-bottom:1px solid var(--rule);font-size:13px}
nav span{color:var(--quiet)}nav .push{margin-left:auto}#go{width:3.2em;margin-left:4px;text-align:center}
main{padding:28px 16px;overflow-x:auto}
img{display:block;margin:0 auto 24px;background:#fff;border-radius:4px;box-shadow:0 1px 3px rgba(0,0,0,.12),0 8px 28px rgba(0,0,0,.10);max-width:none}
</style></head><body><nav aria-label="PDF">
<label>Page <input id="go" inputmode="numeric" value="1"></label><span>of ${sizes.length.toLocaleString('en-US')} · ${escape(identity.typeName)}</span>
<button id="out" class="push" aria-label="Zoom out">−</button><span id="zoom" aria-live="polite">Fit</span><button id="in" aria-label="Zoom in">+</button>
<button id="app">Open in Universal Viewer App</button></nav><main id="pages"></main>
<script nonce="${nonce}">
const vs=acquireVsCodeApi(),$=id=>document.getElementById(id),sizes=${JSON.stringify(sizes)},blank='data:image/gif;base64,R0lGODlhAQABAAAAACwAAAAAAQABAAA=';
let zoom=1;const wanted=new Map(),pages=sizes.map(([w,h],i)=>{const m=new Image();m.src=blank;m.alt='Page '+(i+1);m.dataset.n=i+1;$('pages').append(m);return m});
function layout(){const room=Math.min(document.documentElement.clientWidth-32,900);pages.forEach((m,i)=>{const w=Math.max(80,room*zoom);m.style.width=w+'px';m.style.height=w*sizes[i][1]/sizes[i][0]+'px'});$('zoom').textContent=zoom===1?'Fit':Math.round(zoom*100)+'%'}
function ask(m){const width=Math.min(4000,Math.round(m.clientWidth*devicePixelRatio));if(wanted.get(m)===width)return;wanted.set(m,width);vs.postMessage({type:'render',page:+m.dataset.n,width})}
const near=new Set();
const watch=new IntersectionObserver(es=>es.forEach(e=>{const m=e.target;if(e.isIntersecting){near.add(m);ask(m)}else{near.delete(m);wanted.delete(m);m.src=blank;vs.postMessage({type:'cancel',page:+m.dataset.n})}}),{rootMargin:'800px'});
layout();pages.forEach(m=>watch.observe(m));
addEventListener('message',e=>{const m=pages[e.data.page-1];if(m&&wanted.get(m)===e.data.width){if(e.data.png)m.src='data:image/png;base64,'+e.data.png;else m.alt='Page '+e.data.page+' could not be drawn'}});
let later;const again=()=>{clearTimeout(later);later=setTimeout(()=>near.forEach(ask),150)};
function scale(z){const y=scrollY/Math.max(1,document.body.scrollHeight);zoom=Math.min(4,Math.max(.25,z));layout();scrollTo(0,y*document.body.scrollHeight);again()}
$('in').onclick=()=>scale(zoom*1.25);$('out').onclick=()=>scale(zoom/1.25);addEventListener('resize',()=>{layout();again()});
$('app').onclick=()=>vs.postMessage({type:'app'});
$('go').onchange=e=>{const m=pages[Math.min(pages.length,Math.max(1,parseInt(e.target.value,10)||1))-1];if(m)scrollTo(0,m.offsetTop-60)};
addEventListener('scroll',()=>{if(document.activeElement===$('go'))return;const m=pages.find(p=>p.getBoundingClientRect().bottom>120);if(m)$('go').value=m.dataset.n},{passive:true});
</script></body></html>`;
}

async function showPdf(extensionPath, uri, panel, identity) {
  const file = uri.fsPath, sizes = await pdfSizes(extensionPath, file);
  const queue = [];
  let busy = 0, closed = false;
  panel.onDidDispose(() => { closed = true; queue.length = 0; });
  const next = () => {
    while (busy < 3 && queue.length) {
      const job = queue.pop(); // the page scrolled to last matters most
      busy++;
      pdfPage(extensionPath, file, job.page, job.width).then(b => b.toString('base64'), () => null).then(png => {
        busy--;
        if (!closed) { panel.webview.postMessage({ ...job, png }); next(); }
      });
    }
  };
  const drop = page => { const i = queue.findIndex(j => j.page === page); if (i >= 0) queue.splice(i, 1); };
  panel.webview.options = { enableScripts: true, localResourceRoots: [] };
  panel.webview.onDidReceiveMessage(m => {
    if (m.type === 'app') return openInApp(uri);
    if (!Number.isInteger(m.page) || m.page < 1 || m.page > sizes.length) return;
    drop(m.page);
    if (m.type === 'render' && Number.isInteger(m.width)) { queue.push({ page: m.page, width: m.width }); next(); }
  });
  panel.webview.html = pdfHtml(sizes, identity);
}

async function openInApp(uri) {
  try { await new Promise((resolve, reject) => execFile('/usr/bin/open', ['-b', APP_ID, uri.fsPath], e => (e ? reject(e) : resolve()))); }
  catch { vscode.window.showErrorMessage('The Universal Viewer app could not be opened. Check that it is in your Applications folder.'); }
}

class Provider {
  constructor(context) { this.context = context; }
  openCustomDocument(uri) { return { uri, dispose() {} }; }

  async resolveCustomEditor(document, panel) {
    const file = document.uri.fsPath;
    let identity;
    try {
      if (document.uri.scheme !== 'file') throw new Error('Only files on this Mac can be shown.');
      identity = await identify(this.context.extensionPath, file);
    } catch (error) {
      panel.webview.html = `<!DOCTYPE html><html lang="en"><body><p role="alert">${escape(error.message)}</p></body></html>`;
      return;
    }
    if (!identity.nameMismatch && (identity.kind === 'text' || identity.kind === 'table' || identity.mediaType.endsWith('spreadsheetml.sheet'))) {
      try { return await showViews(this.context.extensionPath, document.uri, panel, identity); }
      catch { /* no other views, or too damaged for them: carry on below */ }
    }
    const editor = editorFor(identity, file);
    if (editor) {
      const column = panel.viewColumn;
      // Let VS Code finish opening this tab before replacing it.
      setTimeout(async () => {
        try {
          await vscode.commands.executeCommand('vscode.openWith', document.uri, editor, column);
          panel.dispose();
        } catch (error) { vscode.window.showErrorMessage(`Universal Viewer: ${error.message}`); }
      }, 0);
      return;
    }
    if (identity.kind === 'pdf') {
      // A damaged or locked PDF falls through to the hex view.
      try { return await showPdf(this.context.extensionPath, document.uri, panel, identity); }
      catch (error) { vscode.window.showWarningMessage(error.message); }
    }
    panel.webview.options = { enableScripts: true, localResourceRoots: [] };
    panel.webview.onDidReceiveMessage(async message => {
      if (message.type === 'app') return openInApp(document.uri);
      if (message.type !== 'page') return;
      try { panel.webview.postMessage(await readPage(file, message.offset)); }
      catch (error) { panel.webview.postMessage({ error: error.message, start: 0, last: 0 }); }
    });
    panel.webview.html = page(panel.webview, identity, path.basename(file));
  }
}

function activate(context) {
  const provider = new Provider(context);
  const target = uri => uri ?? vscode.window.tabGroups.activeTabGroup.activeTab?.input?.uri;
  for (const view of ['universalViewer.view', 'universalViewer.any']) {
    context.subscriptions.push(vscode.window.registerCustomEditorProvider(view, provider, { supportsMultipleEditorsPerDocument: true }));
  }
  context.subscriptions.push(
    vscode.commands.registerCommand('universalViewer.open', uri => {
      if (target(uri)) return vscode.commands.executeCommand('vscode.openWith', target(uri), 'universalViewer.any');
    }),
    vscode.commands.registerCommand('universalViewer.openInApp', uri => { if (target(uri)) return openInApp(target(uri)); }));
}

module.exports = { activate, deactivate() {}, _test: { editorFor, hexRows, readPage, identify, page, PAGE, pdfSizes, pdfPage, pdfHtml, viewData, viewHtml } };
