# How to sync two peers

Two documents converge once each has imported everything the other one knows. This guide
shows how to move only what is missing, and how to keep two peers in step as they edit. How
the data travels between them is up to you.

The examples assume two documents with some independent edits:

```elixir
a = Lorax.new_doc(peer_id: 1)
b = Lorax.new_doc(peer_id: 2)

{:ok, ma} = Lorax.Doc.get_map(a, "root")
:ok = Lorax.Map.put(ma, "x", 1)
:ok = Lorax.Doc.commit(a)

{:ok, mb} = Lorax.Doc.get_map(b, "root")
:ok = Lorax.Map.put(mb, "y", 2)
:ok = Lorax.Doc.commit(b)
```

## Pull what the other side is missing

Ask the other peer for its version vector, export the operations it lacks, and import them
there:

```elixir
vv_of_b = Lorax.Doc.oplog_vv(b)
update = Lorax.Doc.export!(a, {:updates, vv_of_b})
%{success: _spans, pending: nil} = Lorax.Doc.import!(b, update)
```

Do the same in the other direction to finish the exchange:

```elixir
update = Lorax.Doc.export!(b, {:updates, Lorax.Doc.oplog_vv(a)})
Lorax.Doc.import!(a, update)
Lorax.Doc.get_deep_value(a) == Lorax.Doc.get_deep_value(b)
#=> true
```

Version vectors are plain `%{peer => counter}` maps. To send one over the wire, encode it
with `Lorax.VersionVector.encode/1` and decode it on the other side with
`Lorax.VersionVector.decode/1`:

```elixir
wire = Lorax.VersionVector.encode(Lorax.Doc.oplog_vv(a))
{:ok, vv} = Lorax.VersionVector.decode(wire)
vv == Lorax.Doc.oplog_vv(a)
#=> true
```

## Tell who is ahead

`Lorax.VersionVector.compare/2` answers whether one peer has operations the other lacks. It
can return `:concurrent` when each side has something the other does not:

```elixir
:ok = Lorax.Map.put(ma, "z", 3)
:ok = Lorax.Doc.commit(a)

Lorax.VersionVector.compare(Lorax.Doc.oplog_vv(a), Lorax.Doc.oplog_vv(b))
#=> :gt

:ok = Lorax.Map.put(mb, "w", 4)
:ok = Lorax.Doc.commit(b)

Lorax.VersionVector.compare(Lorax.Doc.oplog_vv(a), Lorax.Doc.oplog_vv(b))
#=> :concurrent
```

## Stream every local commit

To keep a peer in step without asking for version vectors, subscribe to its local updates and
forward each binary. The subscription lasts until the receiving process exits or you call
`Lorax.Events.unsubscribe/1`.

A local update depends on everything that came before it, so first bring both peers level:

```elixir
Lorax.Doc.import!(b, Lorax.Doc.export!(a, {:updates, Lorax.Doc.oplog_vv(b)}))
Lorax.Doc.import!(a, Lorax.Doc.export!(b, {:updates, Lorax.Doc.oplog_vv(a)}))
```

Then subscribe and forward:

```elixir
{:ok, sub} = Lorax.Events.subscribe_local_update(a)

:ok = Lorax.Map.put(ma, "k", "v")
:ok = Lorax.Doc.commit(a)

receive do
  {:lorax_local_update, id, update} when id == sub.id -> Lorax.Doc.import!(b, update)
after
  1000 -> raise "no update"
end

Lorax.Map.get(mb, "k")
#=> "v"
```

Local updates carry only the operations of that commit. A peer that missed one, because it
was offline or the message was lost, has to catch up with a pull as shown above. Imports do
not produce local updates, so relaying peers do not echo changes back.

## Import updates that arrive out of order

When an update depends on operations that have not arrived yet, `import/3` reports them under
`pending` and applies them once the missing part is imported. If you hold several blobs at
once, `Lorax.Doc.import_batch/2` resolves their dependencies in a single call:

```elixir
c = Lorax.new_doc(peer_id: 3)
{:ok, mc} = Lorax.Doc.get_map(c, "root")
:ok = Lorax.Map.put(mc, "first", 1)
:ok = Lorax.Doc.commit(c)
first = Lorax.Doc.export!(c, :updates)
vv_after_first = Lorax.Doc.oplog_vv(c)
:ok = Lorax.Map.put(mc, "second", 2)
:ok = Lorax.Doc.commit(c)
second = Lorax.Doc.export!(c, {:updates, vv_after_first})

d = Lorax.new_doc(peer_id: 4)
%{pending: pending} = Lorax.Doc.import!(d, second)
pending != nil
#=> true

%{pending: nil} = Lorax.Doc.import_batch!(d, [second, first])
Lorax.Doc.get_deep_value(d)
#=> %{"root" => %{"first" => 1, "second" => 2}}
```

## Bootstrap a new peer

A peer that has nothing yet is best served a snapshot, which contains the state and the
history:

```elixir
snapshot = Lorax.Doc.export!(a, :snapshot)
{:ok, newcomer} = Lorax.Doc.from_snapshot(snapshot)
Lorax.Doc.get_deep_value(newcomer) == Lorax.Doc.get_deep_value(a)
#=> true
```

The restored document has a fresh random peer id. Call `Lorax.Doc.set_peer_id/2` before its
first edit to choose one.

See `t:Lorax.Doc.export_mode/0` for every export mode, and the
[Persist and restore guide](persist_and_restore.md) for storing snapshots.

For copies of a document that run as processes, `Lorax.Document` does this exchange for you,
including the catch-up of late joiners and the repair of lost messages; see
[How to sync documents across a cluster](sync_documents_across_a_cluster.md).
