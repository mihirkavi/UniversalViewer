# Universal Viewer for VS Code

Opens any file by what it contains, read-only. macOS on Apple silicon. Not on the Marketplace; build it with `scripts/build_extension.sh`.

- Text, tables and common images open in VS Code's own editors.
- Word, PowerPoint, iWork, OpenDocument, RTF and older Excel show macOS's own Quick Look preview. When that fails, iWork files show their built-in picture and others go through LibreOffice, if installed.
- QuickTime video and audio play directly, or as a converted copy when VS Code can't decode them. `.wma` needs ffmpeg, which macOS doesn't include.
- HEIC and TIFF, SQLite tables (first 1,000 rows, opened read-only), ZIP listings, font samples and Google Drive shortcuts also open here.
- CSV and HTML can be shown rendered: right-click, **Reopen Editor With…**, **Mac File Viewer (rendered)**. A page's scripts stay off until you click **Allow scripts**; pictures, styles and fonts it links to on the web do load.
- Previews made by macOS are off in Restricted Mode.
- Excel opens in Universal Viewer. CSV, TSV, JSON and Markdown do too when you choose Open with Universal Viewer. Buttons switch the same content between document, table, tree and JSON, and the page follows changes to the file. Edit as Text opens the normal editor.
- To open every CSV this way, add `"*.{csv,tsv}": "universalViewer.any"` to `workbench.editorAssociations`.
- PDFs show as pages, drawn by macOS as they scroll into view, with zoom and go to page. Text in them can't be selected here; the app can do that.
- Everything else shows its real type, a hex view at any size and a button to open it in the Universal Viewer app.

Right-click a file for **Open with Universal Viewer**, or a file or folder for **Open in Universal Viewer App**. **Open in Mac File Viewer** tries Quick Look on any file.

If you had the separate Mac File Viewers extension (`mihirkavishwar.file-viewers`), uninstall it: it is now part of this one, and both register the same editors.

Converted copies are kept in the extension's own storage folder. Your files are never changed.

`bin/uview` is built from this repository by `scripts/build_extension.sh`. `scripts/test_extension.sh` tests in a separate, temporary VS Code. `node vscode/test/smoke.js` checks only the Mac previews.
