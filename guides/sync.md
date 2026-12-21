# Sync

Two documents converge once each has imported everything the other knows. Lorax moves that
knowledge as plain binaries; the transport is up to you.

## Export modes

`Lorax.Doc.export/2` takes a mode:

  * `:snapshot` for the full state and history, the best way to bootstrap a new replica.
  * `:updates` for all operations, and `{:updates, version_vector}` for the operations the
    holder of `version_vector` is missing.
  * `{:shallow_snapshot, frontiers}` for the state plus history only since `frontiers`.
  * `{:state_only, frontiers | nil}` and `{:snapshot_at, frontiers}` for a state without
    full history or a snapshot at a past version.
  * `{:updates_in_range, [{peer, start, end}]}` for explicit operation spans.

```elixir
snapshot = Lorax.Doc.export!(a)
{:ok, b} = Lorax.Doc.from_snapshot(snapshot)
```

## Pull-style sync

```elixir
vv = Lorax.Doc.oplog_vv(b)
update = Lorax.Doc.export!(a, {:updates, vv})
%{success: _spans, pending: nil} = Lorax.Doc.import!(b, update)
```

Version vectors are `%{peer => counter}` maps and can be serialised with
`Lorax.VersionVector.encode/1` and `decode/1`; frontiers (`[{peer, counter}]`) with
`Lorax.Frontiers`. The result of an import lists the applied spans and any `pending` spans that
wait for missing dependencies; importing the missing part later completes them.

## Push-style sync across processes

`Lorax.Events.subscribe_local_update/2` sends each local commit as a message to a process.
Forward it over your transport (a Phoenix channel, a distributed Erlang message, a socket) and
import it on the other side. The subscription lasts until the receiving process exits or you
call `Lorax.Events.unsubscribe/1`:

```elixir
{:ok, _sub} = Lorax.Events.subscribe_local_update(a, self())

:ok = Lorax.Map.put(map, "k", "v")
:ok = Lorax.Doc.commit(a)

receive do
  {:lorax_local_update, _sub_id, update} -> Lorax.Doc.import!(b, update)
end
```

Update payloads of 64 bytes or more are resource binaries (see [Zero copy](zero_copy.md)); when
sending them to another node they are serialised like any binary.

## Batches

`Lorax.Doc.import_batch/2` imports a list of blobs at once and resolves dependencies between
them, which avoids pending states when updates arrive out of order. Each blob is copied once
because Loro takes ownership of the data.

## JSON updates

`Lorax.Doc.export_json_updates/3` and `import_json_updates/2` give a human-readable
representation of the same operations, useful for debugging and tooling.

## Presence

Cursors and selections should not live in the document history. Use `Lorax.EphemeralStore`
for them and sync it with `encode/2`, `encode_all/1` and `apply/2`.
