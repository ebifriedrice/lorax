# Changelog

## 0.1.0 (unreleased)

Initial release, tracking Loro 1.21.2.

- Documents, with snapshot, update, shallow-snapshot and JSON exports and imports.
- Map, List, MovableList, Text (including rich text marks and cursors), Tree and Counter containers.
- Time travel: checkout, fork, diff, apply_diff and revert_to.
- Event subscriptions delivered as messages, and local-update streams.
- UndoManager and EphemeralStore for presence-style state.
- Zero-copy decoding of inputs and resource-binary outputs for large payloads.
- Optional precompiled NIFs through RustlerPrecompiled.
