# How to write a storage adapter

A storage adapter is a module that implements `Lorax.Storage`. This guide builds a small one
that keeps each document in a map inside an `Agent`, shows how to test it with the same suite
the shipped adapters use, and lists what a real adapter must guarantee.

## The behaviour

A storage keeps, for every document id, a snapshot and an ordered log of updates. The
callbacks are `init/1`, `load/2`, `append_update/4`, `compact/5`, `delete/2` and `list/1`, plus
an optional `child_spec/1` for a process the adapter needs. Their contracts are in
`Lorax.Storage`; the two that carry the design are:

  * `append_update/4` returns a sequence number, starting at 1 and growing by one for each
    update of the document.
  * `compact/5` stores a snapshot and removes the updates up to and including a covered
    sequence number, as one step. Updates with a higher number must survive.

## A first adapter

The adapter needs a process to hold the data, so it implements `child_spec/1`, and it passes
the process name through its state. The instance starts the child before it calls `init/1`:

```elixir
defmodule AgentStorage do
  @behaviour Lorax.Storage

  @impl true
  def child_spec(opts) do
    %{id: __MODULE__, start: {Agent, :start_link, [fn -> %{} end, [name: name(opts)]]}}
  end

  @impl true
  def init(opts), do: {:ok, name(opts)}

  @impl true
  def load(agent, id) do
    doc = Agent.get(agent, &Map.get(&1, id, %{snapshot: nil, updates: [], last_seq: 0}))
    {:ok, %{doc | updates: Enum.map(doc.updates, &elem(&1, 1))}}
  end

  @impl true
  def append_update(agent, id, update, _opts) do
    Agent.get_and_update(agent, fn docs ->
      doc = Map.get(docs, id, %{snapshot: nil, updates: [], last_seq: 0})
      seq = doc.last_seq + 1
      doc = %{doc | updates: doc.updates ++ [{seq, update}], last_seq: seq}
      {{:ok, seq}, Map.put(docs, id, doc)}
    end)
  end

  @impl true
  def compact(agent, id, snapshot, covered, _opts) do
    Agent.update(agent, fn docs ->
      doc = Map.get(docs, id, %{snapshot: nil, updates: [], last_seq: 0})
      covered = if covered == :all, do: doc.last_seq, else: covered
      kept = Enum.filter(doc.updates, fn {seq, _} -> seq > covered end)
      Map.put(docs, id, %{doc | snapshot: snapshot, updates: kept})
    end)
  end

  @impl true
  def delete(agent, id), do: Agent.update(agent, &Map.delete(&1, id))

  @impl true
  def list(agent), do: {:ok, Agent.get(agent, &Map.keys/1)}

  defp name(opts), do: Module.concat(Keyword.fetch!(opts, :instance), "AgentStorage")
end
```

Lorax adds `:instance`, the name of the instance, to the options the adapter receives, which
is the way to name processes and tables so that several instances can coexist. Use the adapter
like any other:

```elixir
{:ok, _} = Lorax.start_link(name: MyApp.AgentLorax, storage: {AgentStorage, []})
{:ok, doc} = Lorax.open(MyApp.AgentLorax, "a")

Lorax.Document.edit(doc, fn d ->
  {:ok, text} = Lorax.Doc.get_text(d, "t")
  :ok = Lorax.Text.insert(text, 0, "stored by an agent")
end)

:ok = Lorax.close(MyApp.AgentLorax, "a")
{:ok, doc} = Lorax.open(MyApp.AgentLorax, "a")
Lorax.Document.value(doc)
#=> %{"t" => "stored by an agent"}
```

## What a real adapter must guarantee

**Concurrency.** The state returned by `init/1` is shared by every document process of the
instance. Calls for different documents arrive concurrently, so do not funnel them through one
process unless the backend forces you to. The shipped adapters use ETS and the database's own
concurrency. Calls for one document come from one process, but a compaction may overlap an
append in a different process of the same node during a restart, so the sequence-number rule
must hold regardless.

**Atomic compaction.** A reader that calls `load/2` while `compact/5` runs must see either the
old state or the new one, or a new snapshot with updates it already covers. It must never see
an old snapshot with the updates already deleted. If the backend has no transactions, write the
snapshot first and delete the updates second, and read in the opposite order, as the memory
adapter does. Loro imports are idempotent, so a snapshot that overlaps its updates is harmless.

**Durability.** The `opts` of `append_update/4` and `compact/5` contain
`durability: :buffered | :sync`. Honour `:sync` if your medium can, otherwise ignore it.

**Sequence numbers survive compaction.** `last_seq` returned by `load/2` is the highest number
ever assigned, including the numbers of removed updates, so the document never reuses one.
Persist it with the snapshot if you remove all the updates.

**Errors.** Return `{:error, reason}` rather than raising. A failed append stops the document,
so the edit that caused it is not acknowledged as stored. A failed compaction is logged and
retried at the next opportunity.

## Test it

The shipped adapters share one suite, `Lorax.StorageCase`, which lives in `test/support` of
Lorax and is not part of the released library. Copy it into your project if you want the same
coverage, or write the equivalent checks: empty load, ordering, compaction keeping later updates,
a writer racing a compactor, delete, list and, for durable adapters, a reopened store. A test
module of the shipped suite is two lines:

```text
defmodule MyApp.AgentStorageTest do
  use Lorax.StorageCase, adapter: AgentStorage, options: fn _dir -> [] end
end
```
