# Universal Viewer

A small, fast, read-only Mac app that opens any file or folder. It identifies files by their contents, not just their names, and falls back to a hex view, so every readable file shows something.

**Status:** 0.1.0, first working version. App and VS Code extension run on this Mac (macOS 14 or newer); not signed for distribution. The spec comes from Mihir's description and has not yet been checked against the original idea in Manifest.

## What it shows

| Files | How |
|---|---|
| Folders | Sidebar tree, read one level at a time |
| Text, code, JSON, XML, HTML source | Text view with find. First 4 MB of larger files |
| CSV, TSV | Table. Up to 4 MB or 50,000 rows |
| Images, camera RAW, SVG | ImageIO, decoded at up to 4,096 px; SVG through AppKit |
| PDF | PDFKit |
| Audio, video | AVFoundation. Formats macOS can't play (such as MKV) won't play here either |
| ZIP | List of contents, never extracted |
| Fonts | Type specimen |
| Word, Excel, PowerPoint, iWork, RTF, EPUB, 3D | macOS Quick Look, as far as it supports the format |
| Everything else | Hex view at any size |

**View** (⌘1 to ⌘4) switches any file between Auto, Text, Hex and Quick Look.

## Standards

IANA media types, WHATWG MIME Sniffing signatures and text rule, Unicode byte order marks, RFC 4180 (CSV), PKWARE APPNOTE with ZIP64, ISO/IEC 14496-12 (MP4 family). These guide the code; no certification or full conformance is claimed.

## Build, test, run

```sh
swift test
scripts/build_app.sh                    # makes build/Universal Viewer.app
scripts/build_extension.sh              # makes build/universal-viewer.vsix
scripts/test_extension.sh               # tests it in a temporary VS Code
.build/debug/uview FILE...              # prints each file's real type as JSON
.build/debug/UniversalViewer --render FILE OUT.png   # draws one file for checking
```

## Layout

- `Sources/ViewerCore`: identification and parsers, no interface code
- `Sources/UniversalViewer`: the Mac app
- `Sources/uview`: command-line tool
- `vscode`: the VS Code extension (see its README)
- `App`: Info.plist and sandbox permissions
- `Tests`, `scripts`

## Privacy

Sandboxed, with read-only access to what you open. The app has no network code. It holds the outgoing-network permission only because macOS's Office previews need it (see `DECISIONS.md`).
