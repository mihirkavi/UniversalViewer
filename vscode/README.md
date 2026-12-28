# Universal Viewer for VS Code

Opens any file by what it contains, read-only. macOS on Apple silicon. Not on the Marketplace; build it with `scripts/build_extension.sh`.

- Text, tables and common images open in VS Code's own editors.
- Office files, media, fonts, ZIP and SQLite go to the Mac File Viewers extension (not public) when it is installed. Without it, they show their type, a hex view and a button to open the app.
- Excel opens in Universal Viewer. CSV, TSV, JSON and Markdown do too when you choose Open with Universal Viewer. Buttons switch the same content between document, table, tree and JSON, and the page follows changes to the file. Edit as Text opens the normal editor.
- To open every CSV this way, add `"*.{csv,tsv}": "universalViewer.any"` to `workbench.editorAssociations`.
- PDFs show as pages, drawn by macOS as they scroll into view, with zoom and go to page. Text in them can't be selected here; the app can do that.
- Everything else shows its real type, a hex view at any size and a button to open it in the Universal Viewer app.

Right-click a file for **Open with Universal Viewer**, or a file or folder for **Open in Universal Viewer App**.

`bin/uview` is built from this repository by `scripts/build_extension.sh`. `scripts/test_extension.sh` tests in a separate, temporary VS Code.
