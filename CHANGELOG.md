# Changelog

## 0.1.0 (unreleased)

Initial release, tracking Loro 1.21.2.

- Documents, with snapshot, update, shallow-snapshot and JSON exports and imports.
- Map, List, MovableList, Text (including rich text marks and cursors), Tree and Counter containers.
- Time travel: checkout, fork, diff, apply_diff and revert_to.
- Event subscriptions delivered as messages, and local-update streams. A subscription stays
  active until `Lorax.Events.unsubscribe/1` or the exit of the receiving process, like
  `Phoenix.PubSub`; dropping the returned struct does not cancel it, and `Lorax.Events.alive?/1`
  reports its state.
- UndoManager and EphemeralStore for presence-style state.
- Zero-copy decoding of inputs and resource-binary outputs for large payloads.
- Optional precompiled NIFs through RustlerPrecompiled.
- Memory budgets and spill to disk: `Lorax.Doc.set_memory_budget/2`, `memory_budget/1`,
  `memory_stats/1`, `reclaim_memory/1`, `reclaim_to_budget/1`, `take_spill_error/1` and the
  cache-freeing functions. Documents with a spill directory move their blocking file work onto
  dirty IO schedulers, failed spill writes are reported as `[:lorax, :spill, :error]` telemetry
  events, and `Lorax.Spill` removes spill files left behind by killed VMs. Budget violations
  surface as `Lorax.Error` of kind `:memory_limit_exceeded`.
- `Lorax.Config`: validated library defaults from the `:lorax` application environment for
  memory budgets, document and undo settings, the ephemeral timeout, spill handling and the
  zero-copy threshold. Options passed to functions override the configuration.
  `Lorax.EphemeralStore.new/0` and `Lorax.UndoManager.new/2` are added for it.
- Documentation organised after Diátaxis: tutorials, how-to guides, explanation and
  module reference, with doctests for the reference examples.
- An OTP layer for running documents. `{Lorax, name: ...}` starts an instance (a supervisor with
  registries, a `:pg` scope, the storage process and dynamic supervisors) and `Lorax.open/3`,
  `close/2`, `whereis/2`, `delete/2` and `list/1` manage documents by id. `Lorax.Document` is the
  process that owns one `Lorax.Doc`: `edit/3`, `read/3`, `value/1`, `export/2`, `apply_update/3`,
  `version/1`, `subscribe/2`, `undo/1`, `redo/1` and `compact/1`. It loads from its storage,
  appends every local and imported update as it happens, compacts into a snapshot after
  `:compact_every` updates and on shutdown, stops when idle and restarts from storage after a
  crash. An `edit/3` or `read/3` function that raises, throws or exits does not crash the
  document: the edit is rolled back from the storage and the failure is re-raised in the caller. Everything works with no configuration.
- Cluster sync over OTP `:pg`: copies of a document that share a scope broadcast their updates,
  catch up when they join, and repair missed messages by exchanging version vectors every
  `:sync_interval`. `cluster: false` keeps a document local, and the scope is configurable.
- `Lorax.Presence`: ephemeral per-topic state around `Lorax.EphemeralStore`, with subscribers,
  expiry sweeps, entries tied to an owner process and sync across a scope.
- `Lorax.Storage`, a behaviour for persistence with sequence-numbered, atomic compaction, and
  three adapters: `Lorax.Storage.Memory` (the default), `Lorax.Storage.File` (snapshot files and
  checksummed update logs) and `Lorax.Storage.RocksDB`, which depends on the Enma-Studios fork of
  erlang-rocksdb (tag v3.2.1) straight from git; the fork downloads its prebuilt NIF by default and
  falls back to a source build.
- New `Lorax.Config` sections `:instance`, `:document` and `:presence`, and telemetry spans for
  `[:lorax, :document, :load | :edit | :compact | :apply_update]` with the events
  `[:lorax, :storage, :append]` and `[:lorax, :sync, :update_received]`.
- Guides for the process layer: a rewritten tutorial, how-tos for the supervision tree, RocksDB,
  storage adapters, clusters, presence and Phoenix channels, and an explanation of the design.
