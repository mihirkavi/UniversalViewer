# Universal Viewer

A small, fast, read-only Mac app that opens any file or folder. It identifies files by their contents, not just their names, and falls back to a hex view, so every readable file shows something.

## Principles

1. **Agents can retrieve any file, blazingly fast.**
2. **People can see the same files, beautifully presented.**

Both use the same core, so a person and an agent get the same answer.

**Status:** 0.5.0, early. App and VS Code extension run on this Mac (macOS 14 or newer); not signed for distribution. Compared with the original idea in Manifest on 2026-12-27; see "Where this is going".

## Where this is going

The original idea is larger than a viewer: **the same information, shown in whatever form a person or agent wants, with no file conversion.**

| Part of the idea | Now |
|---|---|
| Open any file without its own software | Working for common formats; hex for the rest |
| Fast, agent-friendly retrieval | Working |
| Same content in different views (document, table, tree, JSON) | Not built. Only Auto, Text, Hex and Quick Look |
| Say what a view leaves out | Partly: cut-off text and wrong file names are flagged |
| Search by meaning, and links between related files | Not built. Name search, plus Spotlight for words inside files |
| Readable MD or CSV map of a folder | Not built |
| Permissions and encryption for a file or part of one | Not built |

## For agents

`uview mcp` serves three read-only tools over MCP: `find_files`, `read_file` (text from code, PDF, scanned PDF, Word, Excel, PowerPoint, Pages, Numbers, Keynote, RTF; pictures as images; hex for the rest) and `show_file`, which opens a file in the app for the person. Registered on this Mac with Claude Code and Codex:

`read_file` takes `view` (`document`, `table`, `tree`, `json`) and `sheet` (name or number) for Excel, CSV, TSV, JSON and Markdown. Tables are tab-separated with exact values; the first reply lists what the view leaves out.

```sh
claude mcp add --scope user universal-viewer -- "/Applications/Universal Viewer.app/Contents/Helpers/uview" mcp
codex mcp add universal-viewer -- "/Applications/Universal Viewer.app/Contents/Helpers/uview" mcp
```

Measured 2026-12-27 on an 8 GB Apple silicon Mac, home folder of about 5,800 folders, small sample files: search 6 to 12 ms (median), first search 76 ms, repeat reads up to 1 ms, a read 9 GB into a 10 GB file 0.6 ms, 32 MB of memory. Scanned pages, on a clean 12-page test: about 0.2 seconds each, 480 of 480 lines exact; real scans will be less clean. Reading scans raises memory to about 180 MB.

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

**View** (⌘1 to ⌘4) switches any file between Auto, Text, Hex and Quick Look.

## Standards

IANA media types, WHATWG MIME Sniffing signatures and text rule, Unicode byte order marks, RFC 4180 (CSV), PKWARE APPNOTE with ZIP64, ISO/IEC 14496-12 (MP4 family). These guide the code; no certification or full conformance is claimed.

## Build, test, run

```sh
swift test
scripts/install_app.sh                  # builds, installs and prepares text recognition
scripts/build_app.sh                    # only makes build/Universal Viewer.app
scripts/build_extension.sh              # makes build/universal-viewer.vsix
scripts/test_extension.sh               # tests it in a temporary VS Code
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
- `Tests`, `scripts`

## Privacy

The search index lives in memory only. `uview` runs with the permissions of the agent that starts it, and what it reads goes to that agent. The app is sandboxed, with read-only access to what you open. The app has no network code. It holds the outgoing-network permission only because macOS's Office previews need it (see `DECISIONS.md`).
