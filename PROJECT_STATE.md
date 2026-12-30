# Project state (2026-12-27)

**Objective:** agents retrieve any file fast; people see it beautifully presented.
**Version:** app 0.5.0, VS Code extension 0.6.0 (2026-12-30: the Mac File Viewers extension was merged in).
**Checked:** 36 core tests, the VS Code checks in a temporary VS Code, and `Tests/bench/retrieval.py`, whose last run found no wrong or stale answers. Three rounds of strict review on 2026-12-27 found wrong values, stale searches and small files that used up memory. All were fixed; most have a test in `HostileTests.swift`. Searching the top of an exFAT disk was checked by hand.
**Known limits:** a hostile Word file can take about 20 seconds. After three files have run past a minute, reading waits until one ends. ZIP files over 64 MB are memory-mapped, so shortening one while it is read could crash the reader.
**Tried only on made-up files:** Excel (written by openpyxl and XlsxWriter), scans, Pages, Numbers and Keynote.
**Not checked:** playback, EPUB, 3D, drag and drop, find, VoiceOver, scrolling speed, other Macs and macOS versions.
**Known:** HTML is blank in Quick Look, so it opens as source. Reading a PDF is slower than with pypdfium2. Agents find a line in a CSV sooner with grep.
**Next:** tasks 1 and 2 in `TASKS.md`.
