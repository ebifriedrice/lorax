# How to bound memory and spill to disk

A document keeps its state and its whole history in memory. For a long-lived or very large
document that can be more than you want to pay for. Loro can keep a document inside a memory
budget by dropping caches and moving cold data out of RAM, optionally into files on disk. This
guide shows how to set that up from Elixir, how to watch it, and what to do when it cannot
keep up.

Spill files are scratch space. They hold data to relieve memory, they cannot be reopened later
and they disappear with the document. They do not replace
[snapshots](persist_and_restore.md).

## Create a document with a budget

Give the document a memory budget when you create it. `:max_doc_bytes` is the ceiling you
want, and `:spill_dir` is where Loro may put what does not fit:

```elixir
dir = Path.join(System.tmp_dir!(), "lorax_howto_spill")
File.mkdir_p!(dir)

doc =
  Lorax.Doc.new(
    memory_budget: [
      max_doc_bytes: 400_000,
      high_watermark_bytes: 100_000,
      target_watermark_bytes: 50_000,
      spill_dir: dir
    ]
  )

Lorax.Doc.memory_budget(doc)[:max_doc_bytes]
#=> 400000
```

The two watermarks steer the work. When the estimated memory passes the high watermark, Loro
starts freeing caches and moving cold container states out of memory, and it keeps going until
it is back at the target watermark. If you only give `:max_doc_bytes`, they default to about
85% and 70% of it. A `:spill_dir` without any limit makes Loro move data to disk at every
opportunity, so always pair it with `:max_doc_bytes`.

Choose the numbers from what you measure. Fill a representative document without a budget and
read `Lorax.Doc.memory_stats/1`; set the ceiling at what you can afford, not at what the
document needs. Anything above the ceiling that cannot be moved to disk, such as the container
you are actively editing, stays in memory.

## Use the document as usual

Nothing else changes. Edit, commit, export and read as before:

```elixir
text = Lorax.Doc.get_text!(doc, "log")

for i <- 1..200 do
  :ok = Lorax.Text.insert(text, 0, "entry #{i}: " <> String.duplicate("x", 500) <> "\n")
  if rem(i, 10) == 0, do: :ok = Lorax.Doc.commit(doc)
end

:ok = Lorax.Doc.commit(doc)
Lorax.Text.length(text)
#=> 102292
```

Spilling happens at commit boundaries, so commit regularly. A document that is edited for a
long time without committing keeps all those operations in memory.

## See what is spilled

`Lorax.Doc.memory_stats/1` returns the estimated memory by area, in bytes, and how much lives
in spill files. `Lorax.Spill.files/1` lists the files:

```elixir
stats = Lorax.Doc.memory_stats(doc)
stats.spilled_disk_bytes > 0
#=> true
stats.total_bytes < 400_000
#=> true

doc_files = Lorax.Spill.files(dir)
length(doc_files) > 0
#=> true
```

The figures are estimates kept by Loro. They are cheap, so reading them from a periodic
telemetry reporter is fine.

You can ask for a sweep at any time. `Lorax.Doc.reclaim_memory/1` frees what it can and returns
the estimate of freed bytes. `Lorax.Doc.reclaim_to_budget/1` does the same and then tells you
whether the document fits under `:max_doc_bytes`:

```elixir
_freed = Lorax.Doc.reclaim_memory(doc)

case Lorax.Doc.reclaim_to_budget(doc) do
  {:ok, stats} -> {:fits, stats.total_bytes < 400_000}
  {:error, %Lorax.Error{kind: :memory_limit_exceeded}} -> :over_budget
end
#=> {:fits, true}
```

## Be told when spilling fails

If a spill file cannot be written, because the disk is full or the directory became read-only,
no data is lost: it stays in memory. The cost is that the document keeps growing instead of
moving to disk, which defeats the budget. After a commit, an import or a change of the budget,
Lorax checks for such a failure and emits a telemetry event, so attach a handler:

```elixir
defmodule MyApp.LoraxSpillHandler do
  require Logger

  def handle_event([:lorax, :spill, :error], _measurements, %{message: message}, _config) do
    Logger.error("lorax spill failed: #{message}")
  end
end

:telemetry.attach(
  "my-app-lorax-spill",
  [:lorax, :spill, :error],
  &MyApp.LoraxSpillHandler.handle_event/4,
  nil
)
```

The same failure is logged with `Logger.warning/1` unless you turn that off. See
`Lorax.Telemetry` for the event and `Lorax.Config` for the `:spill` options. If you disable the
automatic check, read failures yourself with `Lorax.Doc.take_spill_error/1`; each failure is
returned once.

## Reject oversized imports

`:max_import_blob_bytes` caps a single blob before anything is decoded, which is the cheap way to
protect a document from a peer that sends something huge. A blob over the limit is refused with
the kind `:memory_limit_exceeded`:

```elixir
guarded = Lorax.Doc.new(memory_budget: [max_import_blob_bytes: 100])
update = Lorax.Doc.export!(doc, :updates)

{:error, %Lorax.Error{kind: :memory_limit_exceeded}} = Lorax.Doc.import(guarded, update)
```

`:max_doc_bytes` also makes imports fail when the result cannot fit even after reclaiming.
Local edits are not rejected, so use `reclaim_to_budget/1` when you need to know where you stand.

## Change the budget of a live document

`Lorax.Doc.set_memory_budget/2` replaces the budget. Moving a document to a new spill
directory writes its tables there straight away, and returns an error and leaves the document
unchanged if the directory cannot be used:

```elixir
other = Lorax.Doc.new()

{:error, %Lorax.Error{}} =
  Lorax.Doc.set_memory_budget(other, max_doc_bytes: 1_000_000, spill_dir: "/proc/no/such/dir")

:ok = Lorax.Doc.set_memory_budget(other, max_doc_bytes: 1_000_000)
Lorax.Doc.memory_budget(other)
#=> [max_doc_bytes: 1000000]
```

An empty list removes every limit.

## Make a budget the default

Passing a budget at every `Lorax.Doc.new/1` gets old. Put it in the configuration and every
document, restore and fork picks it up; see [How to configure Lorax](configure_lorax.md). A
per-call `memory_budget:` is merged over the configured one, and `memory_budget: nil` opts out.

When you restore a snapshot, pass the budget to `Lorax.Doc.from_snapshot/2` (or configure it).
The budget is then armed before the snapshot is imported, so the restore itself stays within
it:

```elixir
snapshot = Lorax.Doc.export!(doc)

{:ok, restored} =
  Lorax.Doc.from_snapshot(snapshot, memory_budget: [max_doc_bytes: 400_000, spill_dir: dir])

Lorax.Text.length(Lorax.Doc.get_text!(restored, "log"))
#=> 102292
```

## Clean up

A spill file is deleted when the BEAM garbage-collects the last handle to its document. If the
VM is killed, its files are left behind; the `:lorax` application removes the ones left by dead
processes in the configured spill directory when it starts. To do it yourself, for a directory
that is not configured, call `Lorax.Spill.clean_orphans/1`:

```elixir
Lorax.Spill.clean_orphans(dir)
#=> {:ok, []}
```

Use one directory per application and keep it on a local disk with room for roughly the
size of the document's compressed history. For the lifetime rules and how spilling interacts
with the schedulers, see [Scheduling and concurrency](../explanation/scheduling_and_concurrency.md).
