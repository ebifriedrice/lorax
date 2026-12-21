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
