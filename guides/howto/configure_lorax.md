# How to configure Lorax

Lorax works without configuration. Set the keys below when the defaults do not suit your
deployment, most often to give every document a memory budget. All keys are listed with their
types and defaults in the reference of `Lorax.Config`; this guide shows how to use them.

## Put the configuration in runtime.exs

Runtime configuration lets a release read values from the environment of the machine it runs on:

```elixir
# config/runtime.exs
import Config

config :lorax,
  memory_budget: [
    max_doc_bytes: String.to_integer(System.get_env("LORAX_MAX_DOC_BYTES", "268435456")),
    spill_dir: System.get_env("LORAX_SPILL_DIR", "/var/lib/my_app/lorax-spill")
  ],
  doc: [record_timestamp: true],
  ephemeral_timeout: 10_000
```

The `:lorax` application validates everything when it starts. A mistyped key or a value of the
wrong type stops the boot with a message that names it, for example
`invalid :lorax configuration: invalid value for :ephemeral_timeout option: expected non
negative integer, got: :soon`.

To check a configuration without starting the application, for example in a test, build the
environment and call `Lorax.Config.validate!/0`:

```elixir
Application.put_env(:lorax, :ephemeral_timeout, 10_000)
Lorax.Config.validate!()[:ephemeral_timeout]
#=> 10000
```

## Give every document a memory budget

The `:memory_budget` key is the configuration you are most likely to need. It applies to
documents made by `Lorax.Doc.new/1`, `Lorax.Doc.from_snapshot/2`, `Lorax.Doc.fork/2` and
`Lorax.Doc.fork_at/3`:

```elixir
Application.put_env(:lorax, :memory_budget, max_doc_bytes: 64_000_000)

Lorax.Doc.new() |> Lorax.Doc.memory_budget()
#=> [max_doc_bytes: 64000000]
```

Choosing the values, the spill directory and what to monitor is the subject of
[How to bound memory and spill to disk](bound_memory_and_spill_to_disk.md).

## Override a default for one call

An option passed to a function always wins. A budget is merged over the configured one key by
key, so you only name what differs, and `nil` removes it:

```elixir
Lorax.Doc.new(memory_budget: [max_import_blob_bytes: 1_000_000]) |> Lorax.Doc.memory_budget()
#=> [max_doc_bytes: 64000000, max_import_blob_bytes: 1000000]

Lorax.Doc.new(memory_budget: nil) |> Lorax.Doc.memory_budget()
#=> []

Lorax.Doc.new(memory_budget: [max_doc_bytes: nil]) |> Lorax.Doc.memory_budget()
#=> []
```

The other defaults work the same way. Document settings are overridden with
`Lorax.Doc.new(record_timestamp: false)` and undo settings with
`Lorax.UndoManager.new(doc, max_undo_steps: 10)`.

```elixir
Application.delete_env(:lorax, :memory_budget)
Application.put_env(:lorax, :undo, max_undo_steps: 2)

doc = Lorax.Doc.new()
configured = Lorax.UndoManager.new(doc)
explicit = Lorax.UndoManager.new(doc, max_undo_steps: 5)
map = Lorax.Doc.get_map!(doc, "m")

for i <- 1..4 do
  :ok = Lorax.Map.put(map, "k#{i}", i)
  :ok = Lorax.Doc.commit(doc)
end

{Lorax.UndoManager.undo_count(configured), Lorax.UndoManager.undo_count(explicit)}
#=> {2, 4}
```

## Choose ephemeral timeouts once

`Lorax.EphemeralStore.new/0` uses `:ephemeral_timeout`, which is 30 seconds unless you set it,
so each call site does not need to repeat the number. `Lorax.EphemeralStore.new/1` still takes
an explicit timeout.

## Tune the zero-copy threshold

Outputs shorter than `:copy_threshold` bytes (64 by default) are copied into the process heap,
and longer ones are handed out as binaries that reference native memory. Raise it if you
keep many mid-sized exports around for a long time and want them to stop holding native
memory; lower it if you hand mid-sized payloads between processes and want to avoid copies. The
value is applied when the `:lorax` application starts, so set it in `runtime.exs`. See
[Zero copy across the NIF boundary](../explanation/zero_copy_across_the_nif_boundary.md).

## Control how spill problems are reported

The `:spill` key decides whether leftovers from a killed VM are removed at start
(`clean_orphans_on_start`, on by default), whether Lorax looks for failed spill writes after
commits and imports (`check_errors`, `:after_write` by default) and whether it logs them
(`log_errors`). The telemetry event is documented in `Lorax.Telemetry`.

```elixir
config :lorax, spill: [check_errors: false]
```

With the check off, call `Lorax.Doc.take_spill_error/1` where you want to know.

## Set defaults for the process layer

The `:instance`, `:document` and `:presence` keys are the defaults of the processes that
`{Lorax, name: ...}`, `Lorax.open/3` and `Lorax.Presence.open/3` start: the storage, how long an
idle document stays open, how often it compacts, whether writes are synchronous, and how often
presence is swept.

```text
config :lorax,
  instance: [storage: {Lorax.Storage.File, dir: "/var/lib/myapp/lorax"}],
  document: [idle_timeout: :timer.minutes(30), compact_every: 200],
  presence: [sweep_interval: 2_000]
```

An instance can override them with its own options, and a call to `Lorax.open/3` overrides
both. See [How to run Lorax in your supervision tree](run_lorax_in_your_supervision_tree.md).

## Compile-time options

`:precompiled` is the one key that is read when Lorax is compiled and cannot be set at
runtime. It belongs in `config/config.exs`, as
[How to build and ship precompiled NIFs](ship_precompiled_nifs.md) explains.
