# Agent notes

- Read-only product: never add code that writes to, renames or deletes a user's file.
- `ViewerCore` treats every byte as hostile: use the bounds-checked `Data` helpers, never extract archives, and cap what is read.
- New format: add a signature in `Signature.swift`, a case in `Content.load` and `makeView`, and a test.
- No third-party dependencies without a decision in `DECISIONS.md`. Small size is a feature.
- Quick Look checks need the real app in the front window; `--render` can't capture those previews.
- Test files must be synthetic. State is in `PROJECT_STATE.md`, work in `TASKS.md`.
