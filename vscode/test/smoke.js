// Smoke test: runs each renderer against test/fixtures with a stub `vscode`
// module, writes the resulting webview HTML to test/out/*.html (webview URIs
// mapped to file://), and fails if a renderer throws or shows an error.
// Usage: node vscode/test/smoke.js
'use strict';
const Module = require('module');
const path = require('path');
const fs = require('fs');

const fixtures = path.join(__dirname, 'fixtures');
const FONT = '/System/Library/Fonts/Supplemental/Arial.ttf'; // fonts can't be redistributed, so use one that comes with macOS
const outDir = path.join(__dirname, 'out');
fs.rmSync(outDir, { recursive: true, force: true });
fs.mkdirSync(outDir, { recursive: true });

const fileUri = (p) => ({ fsPath: p, toString: () => `file://${p}` });
const vscodeStub = {
  Uri: { file: fileUri, parse: (s) => ({ toString: () => s }) },
  commands: { executeCommand: async (...a) => { vscodeStub._commands.push(a); } },
  env: { openExternal: async () => {} },
  window: { showErrorMessage: () => {} },
  workspace: { workspaceFolders: [] },
  _commands: [],
};
const origLoad = Module._load;
Module._load = function (req, ...rest) { return req === 'vscode' ? vscodeStub : origLoad.call(this, req, ...rest); };
const { _test } = require('../macViewers.js');
_test.setCacheRoot(path.join(outDir, 'cache'));
fs.mkdirSync(path.join(outDir, 'cache'), { recursive: true });

function panel() {
  const p = {
    html: '', messages: [], disposed: false, viewColumn: 1,
    webview: {
      cspSource: 'file:', options: {},
      asWebviewUri: (u) => ({ toString: () => `file://${u.fsPath}` }),
      postMessage: (m) => { p.messages.push(m); },
    },
    dispose() { p.disposed = true; },
  };
  Object.defineProperty(p.webview, 'html', { set: (v) => { p.html = v; }, get: () => p.html });
  return p;
}

const R = _test.renderers;
const cases = [
  ['sample.docx', (p, f) => R.renderQuickLook(p, f), /Hello/],
  ['sample.pptx', (p, f) => R.renderQuickLook(p, f), /Hello/],
  ['sample.xlsx', (p, f) => R.renderQuickLook(p, f), /Alpha|a/],
  ['sample.rtf', (p, f) => R.renderQuickLook(p, f), /Local page/],
  ['sample.xls', (p, f) => R.renderQuickLook(p, f), /HTML export/],
  ['sample.heic', (p, f) => R.renderImage(p, f), /image\.png/],
  ['sample.tiff', (p, f) => R.renderImage(p, f), /image\.png/],
  ['sample.zip', (p, f) => R.renderZip(p, f), /s\.css/],
  ['sample.ttf', (p, f) => R.renderFont(p, f), /@font-face/],
  ['sample.gdoc', (p, f) => R.renderGoogle(p, f), /docs\.google\.com\/document\/d\/abc123/],
  ['sample.csv', (p, f) => R.renderTable(p, f), /has, comma/],
  ['sample.html', (p, f) => R.renderHtml(p, f), /Allow scripts/],
];

(async () => {
  let failed = 0;
  for (const [name, fn, expect] of cases) {
    const p = panel(); const f = name === 'sample.ttf' ? FONT : path.join(fixtures, name);
    try {
      await fn(p, f);
      const ok = expect.test(p.html) && !/class="msg err"|class="msg  err"/.test(p.html) && !/<div class="msg err">/.test(p.html);
      if (!ok) throw new Error('unexpected output: ' + p.html.replace(/\s+/g, ' ').slice(-300));
      fs.writeFileSync(path.join(outDir, name + '.html'), p.html);
      console.log('ok  ', name);
    } catch (e) { failed++; console.log('FAIL', name, e.message); }
  }
  // Media: page renders; conversion handler produces a playable file.
  for (const [name, kind] of [['sample.caf', 'audio'], ['sample.aiff', 'audio']]) {
    const p = panel(); const f = path.join(fixtures, name);
    try {
      const convert = R.renderMedia(p, f, kind);
      const out = await convert();
      if (!fs.statSync(out).size) throw new Error('empty conversion');
      fs.writeFileSync(path.join(outDir, name + '.html'), p.html);
      console.log('ok  ', name, '->', path.basename(out));
    } catch (e) { failed++; console.log('FAIL', name, e.message); }
  }
  // SQLite: table list + rows handler.
  {
    const p = panel();
    try {
      const rows = await R.renderSqlite(p, path.join(fixtures, 'sample.sqlite'));
      const r = await rows('people');
      if (r.count !== 2 || r.rows[0].name !== 'Ann') throw new Error(JSON.stringify(r));
      const v = await rows('v');
      if (v.count !== 2) throw new Error('view rows');
      if (!/people/.test(p.html) || !/\(view\)/.test(p.html)) throw new Error('table list missing');
      fs.writeFileSync(path.join(outDir, 'sample.sqlite.html'), p.html);
      console.log('ok   sample.sqlite');
    } catch (e) { failed++; console.log('FAIL sample.sqlite', e.message); }
  }
  // Unknown/unsupported file: clear message, no throw.
  {
    const p = panel();
    await R.renderQuickLook(p, path.join(fixtures, 'sample.mpp'));
    if (/Neither macOS Quick Look nor LibreOffice/.test(p.html) || vscodeStub._commands.length) console.log('ok   sample.mpp (graceful)');
    else { failed++; console.log('FAIL sample.mpp', p.html.slice(-200)); }
  }
  // CSV parser edge cases.
  const rows = _test.parseDelimited('a,b\r\n"x ""q""",2\n"multi\nline",3', ',');
  if (rows.length !== 3 || rows[1][0] !== 'x "q"' || rows[2][0] !== 'multi\nline') { failed++; console.log('FAIL csv parser', JSON.stringify(rows)); } else console.log('ok   csv parser');
  console.log(failed ? `${failed} failed` : 'all passed');
  process.exit(failed ? 1 : 0);
})();
