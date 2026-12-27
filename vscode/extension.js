// Universal Viewer for VS Code. Asks the bundled `uview` tool what a file really is, then uses the best
// viewer VS Code has for it. Anything without one gets a paged hex view. It never writes to a file.
const vscode = require('vscode');
const fs = require('fs/promises');
const path = require('path');
const crypto = require('crypto');
const { execFile } = require('child_process');

const APP_ID = 'com.mihirkavishwar.universalviewer';
const PAGE = 16 * 1024;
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
  if (identity.kind === 'text' || identity.kind === 'table') return 'default';
  if (identity.nameMismatch) return null; // other viewers trust the name, which is wrong
  if (identity.kind === 'image' && BUILT_IN_IMAGES.has(ending)) return 'imagePreview.previewEditor';
  if (ending === '.svg') return 'default';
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

function page(webview, identity) {
  const nonce = crypto.randomBytes(16).toString('hex');
  const warning = identity.nameMismatch ? '<p role="alert">⚠︎ The file name says a different type.</p>' : '';
  return `<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>Universal Viewer</title>
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'nonce-${nonce}'; script-src 'nonce-${nonce}'">
<style nonce="${nonce}">
body{font-family:var(--vscode-font-family);color:var(--vscode-foreground);padding:0 16px 24px}
header{position:sticky;top:0;background:var(--vscode-editor-background);padding:12px 0;border-bottom:1px solid var(--vscode-panel-border)}
h1{font-size:1.1em;margin:0 0 4px}p{margin:0 0 8px;color:var(--vscode-descriptionForeground)}
nav{display:flex;gap:6px;align-items:center;flex-wrap:wrap}
button{color:var(--vscode-button-foreground);background:var(--vscode-button-background);border:0;padding:4px 10px;border-radius:3px;cursor:pointer}
button.quiet{color:var(--vscode-button-secondaryForeground);background:var(--vscode-button-secondaryBackground)}
button:disabled{opacity:.5;cursor:default}
input{width:9em;color:var(--vscode-input-foreground);background:var(--vscode-input-background);border:1px solid var(--vscode-input-border,transparent);padding:3px 6px}
pre{font-family:var(--vscode-editor-font-family);font-size:var(--vscode-editor-font-size);line-height:1.5;overflow-x:auto}
</style></head><body><header><h1>${escape(identity.typeName)}</h1>
<p>${escape(identity.mediaType)} · ${identity.size.toLocaleString('en-US')} bytes · <span id="at"></span></p>${warning}
<nav><button id="app">Open in Universal Viewer App</button>
<button class="quiet" id="prev">Previous</button><button class="quiet" id="next">Next</button>
<label>Go to offset (hex) <input id="go" spellcheck="false"></label></nav></header><pre id="hex" tabindex="0"></pre>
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

/** PDF pages as pictures, drawn by macOS only when they scroll into view. */
function pdfHtml(sizes, identity) {
  const nonce = crypto.randomBytes(16).toString('hex');
  return `<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>PDF</title>
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'nonce-${nonce}'; script-src 'nonce-${nonce}'">
<style nonce="${nonce}">
body{margin:0;padding:0;font-family:var(--vscode-font-family);color:var(--vscode-foreground)}
nav{position:sticky;top:0;z-index:1;display:flex;gap:8px;align-items:center;flex-wrap:wrap;padding:8px 16px;background:var(--vscode-editor-background);border-bottom:1px solid var(--vscode-panel-border)}
nav span{color:var(--vscode-descriptionForeground)}nav .push{margin-left:auto}
button{color:var(--vscode-button-secondaryForeground);background:var(--vscode-button-secondaryBackground);border:0;padding:4px 10px;border-radius:3px;cursor:pointer}
input{width:4em;color:var(--vscode-input-foreground);background:var(--vscode-input-background);border:1px solid var(--vscode-input-border,transparent);padding:3px 6px}
main{padding:16px;overflow-x:auto}
img{display:block;margin:0 auto 16px;background:#fff;box-shadow:0 1px 6px rgba(0,0,0,.35);max-width:none}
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
    panel.webview.html = page(panel.webview, identity);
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

module.exports = { activate, deactivate() {}, _test: { editorFor, hexRows, readPage, identify, page, PAGE, pdfSizes, pdfPage, pdfHtml } };
