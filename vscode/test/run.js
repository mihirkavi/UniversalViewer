// Runs inside a separate, throwaway VS Code started by scripts/test_extension.sh.
const vscode = require('vscode');
const fs = require('fs'), os = require('os'), path = require('path'), assert = require('assert');
const wait = ms => new Promise(r => setTimeout(r, ms));

exports.run = async () => {
  const lines = [];
  try {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'uv-ext-'));
    const png = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==', 'base64');
    const cases = [ // name, contents, command, expected editor
      ['a.bin', Buffer.from([0, 1, 2, 255]), 'vscode.open', 'universalViewer.view'],
      ['a.pdf', '%PDF-1.4\n', 'vscode.open', 'universalViewer.view'],
      ['notes.dat', 'plain words\n', 'vscode.open', 'text'],
      ['a.txt', 'hello\n', 'vscode.open', 'text'],
      ['a.txt', 'hello\n', 'universalViewer.open', 'text'],
      ['a.md', '# Title\n', 'universalViewer.open', 'universalViewer.any'],
      ['a.csv', 'a,b\n1,2\n', 'universalViewer.open', 'universalViewer.any'],
      ['a.json', '{"a":[{"b":1}]}', 'universalViewer.open', 'universalViewer.any'],
      ['bad.json', '{', 'universalViewer.open', 'text'],
      ['book.xlsx', fs.readFileSync(path.join(__dirname, '../../Tests/ViewerCoreTests/Fixtures/fleet.xlsx')), 'vscode.open', 'universalViewer.view'],
      ['pic.png', png, 'universalViewer.open', 'imagePreview.previewEditor'],
      ['wrong.zip', png, 'universalViewer.open', 'universalViewer.any'],
      ['a.zip', Buffer.concat([Buffer.from([0x50, 0x4b, 5, 6]), Buffer.alloc(18)]), 'universalViewer.open', 'fileViewers.preview'],
    ];
    for (const [name, body, command, expected] of cases) {
      const file = path.join(dir, name);
      fs.writeFileSync(file, body);
      await vscode.commands.executeCommand('workbench.action.closeAllEditors');
      await vscode.commands.executeCommand(command, vscode.Uri.file(file));
      let got, count;
      for (let i = 0; i < 40; i++) {
        await wait(100);
        const tabs = vscode.window.tabGroups.all.flatMap(g => g.tabs), input = tabs[0]?.input;
        count = tabs.length;
        got = input instanceof vscode.TabInputText ? 'text' : input?.viewType;
        if (got === expected && count === 1 && i > 4) break;
      }
      lines.push(`${got === expected && count === 1 ? 'ok  ' : 'FAIL'} ${command} ${name}: ${got}, ${count} tab(s)`);
    }
    const api = require('../extension.js')._test;
    const big = path.join(dir, 'big.bin');
    fs.writeFileSync(big, 'x'); fs.truncateSync(big, 3 * 2 ** 30);
    const end = await api.readPage(big, 2 ** 40);
    assert.equal(end.start, end.last); assert.equal(end.last + api.PAGE, 3 * 2 ** 30);
    assert.equal((await api.readPage(big, -5)).start, 0);
    assert.ok(api.hexRows(Buffer.from('Hi'), 16).startsWith('00000010  48 69'));
    lines.push('ok   paging in a 3 GB file');
    const root = path.join(__dirname, '..'), pdf = path.join(dir, 'two.pdf');
    fs.writeFileSync(pdf, '%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Count 2/Kids[3 0 R 4 0 R]>>endobj\n' +
      '3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 100]>>endobj\n4 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 100 200]/Rotate 90>>endobj\ntrailer<</Root 1 0 R>>\n');
    assert.deepEqual(await api.pdfSizes(root, pdf), [[200, 100], [200, 100]]);
    const drawn = await api.pdfPage(root, pdf, 2, 400);
    assert.equal(drawn.readUInt32BE(16), 400); assert.equal(drawn.readUInt32BE(20), 200);
    await assert.rejects(api.pdfPage(root, pdf, 3, 400));
    await assert.rejects(api.pdfSizes(root, path.join(dir, 'a.bin')));
    lines.push('ok   PDF page sizes and pictures');
    const sheet = await api.viewData(root, path.join(dir, 'book.xlsx'));
    assert.deepEqual([sheet.view, sheet.sheets, sheet.rows[0]], ['table', ['Fleet', 'Old & gone'], ['2', 'Ospréy', '2026-12-27', '13%', '$1,234,567.89']]);
    assert.equal((await api.viewData(root, path.join(dir, 'book.xlsx'), 'table', 1)).columns[0], 'A');
    assert.equal((await api.viewData(root, path.join(dir, 'a.json'), 'tree')).tree[0][0], 'a');
    await assert.rejects(api.viewData(root, path.join(dir, 'a.txt')));
    assert.match(await vscode.commands.executeCommand('markdown.api.render', (await api.viewData(root, path.join(dir, 'a.csv'), 'document')).text), /<table/);
    lines.push('ok   document, table, tree and JSON data');
  } catch (error) { lines.push('FAIL ' + error.stack); }
  fs.writeFileSync(process.env.UV_RESULT, lines.join('\n') + '\n');
  if (lines.some(l => l.startsWith('FAIL'))) throw new Error('tests failed');
};
