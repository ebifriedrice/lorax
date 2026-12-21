# How to persist and restore a document

A document persists as binaries. You can store a snapshot, a log of updates, or both, in a
file, a database or an object store. Lorax does not touch the storage itself.

The examples use a document with a little history:

```elixir
doc = Lorax.new_doc(peer_id: 1)
{:ok, text} = Lorax.Doc.get_text(doc, "body")

for word <- ["one ", "two ", "three"] do
  :ok = Lorax.Text.insert(text, Lorax.Text.length(text), word)
  :ok = Lorax.Doc.commit(doc)
end
```

> #### Spilling to disk is not persistence {: .warning}
>
> A document that spills to disk, see
> [How to bound memory and spill to disk](bound_memory_and_spill_to_disk.md), keeps scratch
> files that disappear with the document and cannot be reopened. They do not survive a restart
> and are not a backup. Everything on this page still applies: export snapshots or updates and
> store them yourself.

## Save and load a snapshot

A snapshot holds the state and the whole history:

```elixir
path = Path.join(System.tmp_dir!(), "lorax_howto_snapshot.bin")
File.write!(path, Lorax.Doc.export!(doc, :snapshot))

{:ok, restored} = path |> File.read!() |> Lorax.Doc.from_snapshot()
Lorax.Doc.get_deep_value(restored)
#=> %{"body" => "one two three"}
```

A restored document gets a new random peer id. Call `Lorax.Doc.set_peer_id/2` before its
first edit if you want it to keep editing as a specific peer. Never let two live replicas
share one peer id, because their operations would collide.

## Keep an append-only log of updates

Subscribe to local updates and append each binary to a log. A subscription belongs to the
receiving process, so start it in a process that lives as long as the document does:

```elixir
{:ok, _sub} = Lorax.Events.subscribe_local_update(doc)
:ok = Lorax.Text.insert(text, 0, ">> ")
:ok = Lorax.Doc.commit(doc)

log =
  receive do
    {:lorax_local_update, _id, update} -> [update]
  after
    1000 -> raise "no update"
  end

length(log)
#=> 1
```

To rebuild a document from a snapshot and the updates that followed it, import them in one
batch. `import_batch/2` copes with any order:

```elixir
{:ok, base} = Lorax.Doc.from_snapshot(File.read!(path))
Lorax.Doc.import_batch!(base, log)
Lorax.Doc.get_deep_value(base)
#=> %{"body" => ">> one two three"}
```

Store each update as its own record.

## Trim old history with a shallow snapshot

A shallow snapshot keeps the current state but only the history since a chosen version. It is
smaller, at the price of not being able to check out or diff before that version. Pick the
frontiers to keep history from:

```elixir
frontiers = Lorax.Doc.oplog_frontiers(doc)
shallow = Lorax.Doc.export!(doc, {:shallow_snapshot, frontiers})

{:ok, trimmed} = Lorax.Doc.from_snapshot(shallow)
Lorax.Doc.shallow?(trimmed)
#=> true
Lorax.Doc.get_deep_value(trimmed)
#=> %{"body" => ">> one two three"}
```

## Export only the state

If you never need history, `:state_only` exports the current state compactly:

```elixir
state = Lorax.Doc.export!(doc, {:state_only, nil})
{:ok, flat} = Lorax.Doc.from_snapshot(state)
Lorax.Doc.get_deep_value(flat)
#=> %{"body" => ">> one two three"}
```

## Export a human-readable log

For debugging and tooling, `Lorax.Doc.export_json_updates/3` renders the operations between
two version vectors as JSON. Pass an empty map as the start to get everything:

```elixir
json = Lorax.Doc.export_json_updates!(doc, %{}, Lorax.Doc.oplog_vv(doc))
is_binary(json)
#=> true

other = Lorax.new_doc(peer_id: 2)
{:ok, _} = Lorax.Doc.import_json_updates(other, json)
Lorax.Doc.get_deep_value(other)
#=> %{"body" => ">> one two three"}
```

Choose the format by what you need: snapshots restore fastest, update logs preserve every
step, shallow snapshots bound storage growth, and JSON is for people. See
`t:Lorax.Doc.export_mode/0` for the full list of modes.

If you would rather not manage snapshots and logs yourself, `Lorax.Document` does it for you
with a pluggable storage, see
[How to persist documents with RocksDB](persist_documents_with_rocksdb.md).
