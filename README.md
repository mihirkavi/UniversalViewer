# Universal Viewer

A small, read-only Mac app, command-line tool and MCP server that opens any file or folder. It identifies files by their contents, not just their names, and falls back to a hex view, so every readable file shows something.

1. **Agents can retrieve any file, fast.**
2. **People can see the same files, beautifully presented.**

Both use the same core, so a person and an agent get the same answer.

**Status:** 0.5.0, early. Needs an Apple silicon Mac with macOS 14 or newer, and Xcode's Swift 6 to build. There is no signed download yet.

## For agents

`uview mcp` serves three read-only tools over MCP:

- `find_files` finds files by name. Names are kept in memory and checked against the disk on every call.
- `read_file` returns text from code, PDF, scanned PDF, Word, Excel, PowerPoint, Pages, Numbers, Keynote and RTF, pictures as images, and hex for the rest. For Excel, CSV, TSV, JSON and Markdown, `view` gives the same content as a `document`, `table`, `tree` or `json`, and `sheet` picks one sheet. What a view leaves out is listed first.
- `show_file` opens a file in the app for the person.

```sh
scripts/install_app.sh
claude mcp add --scope user universal-viewer -- "/Applications/Universal Viewer.app/Contents/Helpers/uview" mcp
codex mcp add universal-viewer -- "/Applications/Universal Viewer.app/Contents/Helpers/uview" mcp
```

## How fast is it?

Measured on 2026-12-27 on an Apple M2 with 8 GB of memory. Every run makes new random files with other people's libraries, times the first read of each, and checks every cell or line of the answer. Median milliseconds, lower is better:

| Task | uview server | Best rival tested | Others |
|---|---|---|---|
| Find a file among 60,000, names already in memory | **10** | fd 78 | find 351 |
| The same, server just started | 119 | **fd 78** | |
| The same, one-off `uview find` | 90 | **fd 78** | |
| Excel, 3,000 rows, words and numbers | 15 | calamine 16 | openpyxl 110, markitdown 776 |
| Excel, 3,000 rows, dates and long numbers | 19 | calamine 19 | openpyxl 100, markitdown wrong (rounds long numbers) |
| Word, 600 paragraphs | **3.9** | python-docx 14 | textutil 62, markitdown 180 |
| PowerPoint, 30 slides | **1.2** | python-pptx 5.7 | markitdown 45 |
| PDF, 40 pages | 29 on 4 threads | **pypdfium2 19** on 1 | pypdf 36, pymupdf 88 |
| Plain text, 3,000 lines | 3.0 | **Python `open()` 0.1** | cat 4.9 |

In short: much faster than `fd` once running, level with calamine on Excel, and slower than pypdfium2 on PDF. A bare XML parser can also read Word files faster. The speed comes from the server staying open: one-off commands pay about 10 to 30 ms or more to start.

Does an agent finish sooner? Claude Haiku answered 25 questions about files both ways, five of each kind, and got all of them right both ways. Median seconds:

| | Its own tools | With uview |
|---|---|---|
| Excel | 6.0 | **3.5** |
| PowerPoint | 5.3 | **3.3** |
| Word | 5.9 | **5.0** |
| PDF | 5.6 | 5.5 |
| CSV | **3.8** | 5.7 |
| All | 5.6 | **4.9** |

Most of that time is the model thinking. For a CSV, searching the file with grep is quicker, and uview can't search inside a file yet. This is one small test with one model.

Run them yourself: see `Tests/bench`. Scanned pages were timed separately on a clean 12-page test, at about 0.2 seconds each; real scans will be less clean.

## For people

Thumbnail gallery, folder sidebar, ⌘K to find a file as you type, back and forward (⌘[ and ⌘]), light and dark.

## What it shows

| Files | How |
|---|---|
| Folders | Thumbnail gallery and sidebar tree |
| Markdown | Drawn as a page in the same look as the VS Code preview theme. Text shows the source. Over 512 KB opens as text. Pictures show as their description. |
| Text, code, JSON, XML, HTML source | Text view with find, and colours for code up to 512 KB. First 4 MB of larger files |
| CSV, TSV | Table first; also document, tree and JSON. The table shows the first 4 MB of a larger file |
| Excel (xlsx, xlsm) | Table first, with sheet tabs, dates and number formats; also document, tree, JSON and Quick Look. Charts, pictures, comments and hidden or merged cells are named in the status line, not drawn |
| JSON, JSON Lines | Text first; also document, table and tree |
| Images, camera RAW, SVG | ImageIO, decoded at up to 4,096 px; SVG through AppKit |
| PDF | PDFKit |
| Audio, video | AVFoundation. Formats macOS can't play (such as MKV) won't play here either |
| ZIP | List of contents, never extracted to disk |
| Fonts | Type specimen |
| Word, PowerPoint, older Excel, iWork, RTF, EPUB, 3D | macOS Quick Look, as far as it supports the format |
| Everything else | Hex view at any size |

The buttons above a file, and the **View** menu, switch between the ways it can be shown.

## Standards

IANA media types, WHATWG MIME Sniffing signatures and text rule, Unicode byte order marks, RFC 4180 (CSV), PKWARE APPNOTE with ZIP64, ISO/IEC 14496-12 (MP4 family). These guide the code; no certification or full conformance is claimed.

## Build, test, run

```sh
swift test
scripts/install_app.sh                  # builds, installs and prepares text recognition
scripts/build_app.sh                    # only makes build/Universal Viewer.app
scripts/build_extension.sh              # makes build/universal-viewer.vsix
scripts/test_extension.sh               # tests it in a temporary VS Code; also needs the Mac File Viewers extension, which is not public
uv run Tests/bench/retrieval.py         # the benchmark above
.build/debug/uview FILE...              # prints each file's real type as JSON
.build/debug/UniversalViewer --render FILE OUT.png   # draws one file for checking
```

## Layout

- `Sources/ViewerCore`: identification and parsers, no interface code
- `Sources/ViewerReader`: turns any file into text or a picture for agents
- `Sources/UniversalViewer`: the Mac app
- `Sources/uview`: command-line tool and MCP server
- `vscode`: the VS Code extension (see its README)
- `App`: Info.plist and sandbox permissions
- `Tests`: `ViewerCoreTests` and `bench`
- `scripts`

## Privacy

The search index lives in memory only. `uview` runs with the permissions of the agent that starts it, and what it reads goes to that agent. The app is sandboxed, with read-only access to what you open. The app has no network code. It holds the outgoing-network permission only because macOS's Office previews need it (see `DECISIONS.md`).

## Not built yet

Search by meaning, links between related files, a map of a folder, and permissions for parts of a file. Name search follows no links inside a folder. See `TASKS.md`.

## Licence

No licence has been chosen, so all rights are reserved: you can read the code here, but not reuse it.
