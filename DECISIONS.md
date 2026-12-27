# Decisions (2026-12-27)

1. **Native Mac app in Swift and AppKit.** macOS already has renderers for most formats, so the app stays small. Cost: Mac only. `ViewerCore` is separate from the interface but uses Apple's type database.
2. **Contents decide the type, the name only refines it.** A mismatch is shown in the status line.
3. **Sandbox with `network.client`.** Without it, Word previews spun forever; adding only that permission fixed them. The app itself makes no network requests. Whether Office previews can load remote content is untested.
4. **HTML opens as source.** Quick Look drew the test page blank, and rendering could load remote content.
5. **The VS Code extension routes, it does not duplicate.** It identifies files with `uview`, hands them to VS Code or Mac File Viewers, and draws only the hex view itself.
6. **In-memory index checked on every search, no database or background service.** Re-checking about 5,800 folder dates takes a few milliseconds, results are never stale, and no list of private file names is stored. Revisit if a tree is far larger.
7. **One binary for agents.** `uview` ships inside the app; MCP is written directly on JSON-RPC, with no dependencies.
8. **Scans are read with Apple's Vision, on this Mac, page by page.** Only pages with fewer than 16 characters of their own text are recognised, and a call stops after about 8 seconds with a place to continue. The first use by each newly built program took 43 seconds, whatever the settings, so `install_app.sh` does that once. A macOS update may bring the wait back; run `uview prepare`.
9. **iWork is read by decoding its undocumented parts,** checked against documents made by the apps on 2026-12-27. Unknown parts are skipped. The alternative, driving the Apple apps, is slow and visible.
10. **PDF pages in VS Code are pictures from `uview render`,** not pdf.js, so there is no large dependency.
11. **One look, taken from the Markdown preview theme.** The app's copy is `Look.swift`; the extensions' is `look.css`, identical in this repo and in `vscode-file-viewers`. Change all three together. Documents from Quick Look (Word, Excel, PowerPoint) keep their own design.
12. **Markdown is drawn natively, not in a web view.** Foundation parses it, so nothing is fetched and no HTML or script runs; only web and mail links can be clicked. Files over 24 KB show their first pages at once and the rest is added below, because parsing 500 KB takes about 0.8 seconds.
13. **Views are drawn from one reading of the file, never from a converted copy.** `StructuredFile` reads Excel, CSV, TSV, JSON and Markdown into the same values, and the app, VS Code and agents all use it. A view says what it leaves out. People see formatted values; agents get exact ones. Text becomes a number only when nothing is lost, so `007` stays text. Excel is read by our own scanner because no Apple framework reads it. Limits: 2 million cells a sheet, 64 MB of text; past that, Text and Hex still work.
