# Universal Viewer for VS Code

Opens any file by what it contains, read-only. macOS on Apple silicon. Private, not on the Marketplace.

- Text, tables and common images open in VS Code's own editors.
- Office files, media, fonts, ZIP and SQLite go to the Mac File Viewers extension, when it is installed.
- Markdown opens in the VS Code preview, and CSV and TSV as a table (needs Mac File Viewers), when you choose Open with Universal Viewer.
- PDFs show as pages, drawn by macOS as they scroll into view, with zoom and go to page. Text in them can't be selected here; the app can do that.
- Everything else shows its real type, a hex view at any size and a button to open it in the Universal Viewer app.

Right-click a file for **Open with Universal Viewer**, or a file or folder for **Open in Universal Viewer App**.

`bin/uview` is built from this repository by `scripts/build_extension.sh`. `scripts/test_extension.sh` tests in a separate, temporary VS Code.
