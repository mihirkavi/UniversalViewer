# Decisions (2026-12-27)

1. **Native Mac app in Swift and AppKit.** macOS already has renderers for most formats, so the app stays small. Cost: Mac only. `ViewerCore` is separate from the interface but uses Apple's type database.
2. **Contents decide the type, the name only refines it.** A mismatch is shown in the status line.
3. **Sandbox with `network.client`.** Without it, Word previews spun forever; adding only that permission fixed them. The app itself makes no network requests. Whether Office previews can load remote content is untested.
4. **HTML opens as source.** Quick Look drew the test page blank, and rendering could load remote content.
5. **The VS Code extension routes, it does not duplicate.** It identifies files with `uview`, hands them to VS Code or Mac File Viewers, and draws only the hex view itself.
