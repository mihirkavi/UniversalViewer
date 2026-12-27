# Project state (2026-12-27)

**Objective:** agents retrieve any file blazingly fast; people see it beautifully presented.
**Verified:** 17 tests pass. PNG, HEIC, ZIP, TTF, SQLite (hex), AIFF, CSS and CSV samples, a 10 GB binary and a 215 MB log each loaded in under 1 second with the debug build. In the sandboxed app, Word, Excel and a folder displayed.
**Agents:** MCP find, read and show work; registered with Claude Code and Codex, not yet used from a live session of either.
**Extension:** 0.4.0 built and installed in VS Code; 12 checks pass in a temporary VS Code. App installed in `/Applications`.
**0.3.0:** scans, Pages, Numbers and Keynote text, code colours (light and dark) and PDF pages in VS Code all seen working, on made-up files only.
**0.4.0:** every view uses the Markdown theme's look, light and dark. Opening times match 0.3.0 and agent output is byte-identical on 32 comparisons.
**0.5.0:** the same content as document, table, tree or JSON for Excel, CSV, TSV, JSON and Markdown, in the app, VS Code and `read_file`. 23 tests and 14 VS Code checks pass; output of 61 other files is unchanged. Excel was only tried on made-up files.
**Not verified:** clicking through the views by hand, playback, PowerPoint, iWork, EPUB, 3D, drag and drop, find, VoiceOver, memory use.
**Known:** HTML is blank in Quick Look.
**Next:** task 18 in `TASKS.md`, real Excel files, then task 1.
