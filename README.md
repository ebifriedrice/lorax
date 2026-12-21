# Lorax

Elixir bindings for [Loro](https://loro.dev), a high-performance CRDT library, built on
[Rustler](https://github.com/rusterlium/rustler). Lorax tracks **loro 1.21.2**.

Lorax gives you conflict-free replicated documents made of maps, lists, movable lists,
rich text, trees and counters, with history, time travel, undo, change events and ephemeral
presence state. Large payloads cross the NIF boundary without being copied where possible
(see [Zero copy](#zero-copy-and-schedulers)).

## Installation

```elixir
def deps do
  [
    {:lorax, "~> 0.1.0"}
  ]
end
```

By default the native library is compiled from source, which needs a Rust toolchain.
To download a precompiled library instead, see [Precompiled builds](#precompiled-builds).

## Quick start

```elixir
doc = Lorax.new_doc()

{:ok, map} = Lorax.Doc.get_map(doc, "root")
:ok = Lorax.Map.put(map, "title", "Hello")

{:ok, text} = Lorax.Doc.get_text(doc, "body")
:ok = Lorax.Text.insert(text, 0, "Hello, world")

{:ok, list} = Lorax.Doc.get_list(doc, "items")
:ok = Lorax.List.push(list, 1)
:ok = Lorax.List.push(list, "two")

:ok = Lorax.Doc.commit(doc, message: "initial")

Lorax.Doc.get_deep_value(doc)
#=> %{"body" => "Hello, world", "items" => [1, "two"], "root" => %{"title" => "Hello"}}
```

Edits are staged until `Lorax.Doc.commit/2`. Functions that can fail return `{:ok, value}` or
`{:error, %Lorax.Error{}}`, and most have a `!` variant that raises.

## Syncing two peers

Replicas converge by exchanging binaries. Ask the other side for its version vector, then
export what it is missing:

```elixir
a = Lorax.new_doc()
b = Lorax.new_doc()

{:ok, ma} = Lorax.Doc.get_map(a, "root")
:ok = Lorax.Map.put(ma, "x", 1)
:ok = Lorax.Doc.commit(a)

{:ok, mb} = Lorax.Doc.get_map(b, "root")
:ok = Lorax.Map.put(mb, "y", 2)
:ok = Lorax.Doc.commit(b)

update = Lorax.Doc.export!(a, {:updates, Lorax.Doc.oplog_vv(b)})
Lorax.Doc.import!(b, update)

update = Lorax.Doc.export!(b, {:updates, Lorax.Doc.oplog_vv(a)})
Lorax.Doc.import!(a, update)

Lorax.Doc.get_deep_value(a) == Lorax.Doc.get_deep_value(b)
#=> true
```

For live sync, stream every local commit as an update message and apply it on the other side,
possibly in another process or node:

```elixir
{:ok, _sub} = Lorax.Events.subscribe_local_update(a)
:ok = Lorax.Map.put(ma, "k", "v")
:ok = Lorax.Doc.commit(a)

receive do
  {:lorax_local_update, _sub_id, update} -> Lorax.Doc.import!(b, update)
end
```

See the [Sync guide](guides/sync.md) for export modes, snapshots and batching.

## Events

Subscribers receive messages after a commit, an import or a checkout. Delivery is
asynchronous (a native dispatcher thread sends the messages), so a message arrives shortly
after `commit/2` returns, and messages for one document are ordered.

```elixir
{:ok, sub} = Lorax.Events.subscribe(doc)
:ok = Lorax.Map.put(map, "k", "v")
:ok = Lorax.Doc.commit(doc, origin: "demo")

receive do
  {:lorax_event, id, %Lorax.Event{by: by, origin: origin, events: events}} when id == sub.id ->
    {by, origin, events}
end
#=> {:local, "demo", [%{target: "cid:root-root:Map", path: ["root"], diff: {:map, %{"k" => "v"}}}]}

:ok = Lorax.Events.unsubscribe(sub)
```

A subscription stays active until `unsubscribe/1` is called or the receiving process exits;
dropping the returned struct does not cancel it.

`by` is `:local`, `:import` or `:checkout`. Diffs are `{:text, delta}`, `{:list, delta}`,
`{:map, %{key => value | :deleted}}`, `{:tree, [change]}` or `{:counter, float}`.
See the [Events guide](guides/events.md).

## Undo

```elixir
undo = Lorax.UndoManager.new(doc)
{:ok, text} = Lorax.Doc.get_text(doc, "t")
:ok = Lorax.Text.insert(text, 0, "abc")
:ok = Lorax.Doc.commit(doc)

{:ok, true} = Lorax.UndoManager.undo(undo)
Lorax.Text.to_string(text)
#=> ""
{:ok, true} = Lorax.UndoManager.redo(undo)
Lorax.Text.to_string(text)
#=> "abc"
```

## Ephemeral presence

`Lorax.EphemeralStore` holds transient last-write-wins state such as cursors, with a timeout.
Synchronise stores by exchanging encoded payloads:

```elixir
alice = Lorax.EphemeralStore.new(30_000)
bob = Lorax.EphemeralStore.new(30_000)

:ok = Lorax.EphemeralStore.set(alice, "cursor", %{"pos" => 3})
:ok = Lorax.EphemeralStore.apply(bob, Lorax.EphemeralStore.encode(alice, "cursor"))
Lorax.EphemeralStore.get(bob, "cursor")
#=> %{"pos" => 3}
```

Stores can also be subscribed to: messages `{:lorax_ephemeral, sub_id, %{by, added, updated,
removed}}` report changes and `{:lorax_ephemeral_update, sub_id, binary}` carries payloads to
broadcast to other peers.

## Rich text

```elixir
doc = Lorax.new_doc()
{:ok, text} = Lorax.Doc.get_text(doc, "t")
:ok = Lorax.Text.configure_styles(doc, %{"bold" => :after})
:ok = Lorax.Text.insert(text, 0, "Hello world")
:ok = Lorax.Text.mark(text, 0, 5, "bold", true)

Lorax.Text.to_delta(text)
#=> [%{attributes: %{"bold" => true}, insert: "Hello"}, %{insert: " world"}]
```

## Trees

```elixir
doc = Lorax.new_doc()
{:ok, tree} = Lorax.Doc.get_tree(doc, "outline")

{:ok, root} = Lorax.Tree.create(tree, nil)
{:ok, child} = Lorax.Tree.create(tree, root)
{:ok, [^child]} = Lorax.Tree.children(tree, root)
{:ok, ^root} = Lorax.Tree.parent(tree, child)

{:ok, meta} = Lorax.Tree.meta(tree, root)
:ok = Lorax.Map.put(meta, "title", "Root")
```

Tree node ids are `{peer, counter}` tuples; every node carries a `Lorax.Map` of metadata.

## Zero copy and schedulers

Inputs are decoded by borrowing BEAM memory: binaries and strings you pass in are read in
place. Outputs of 64 bytes or more (exports, snapshots, `Lorax.Text.to_string/1`, large string
and binary values, local update payloads) are resource binaries that point straight at Rust
memory and are freed by the garbage collector. Smaller outputs are copied. Because the memory
is not on the BEAM heap, `:binary.referenced_byte_size/1` of a resource binary reports a small
number rather than the buffer size. `Lorax.Doc.import_batch/2` copies each blob once, since
Loro takes ownership of the data.

Operations that may run long (import, export, checkout, diff and so on) execute on dirty CPU
schedulers, so they do not block normal schedulers. Cheap operations run on normal schedulers.
`LoroValue::Binary` values are represented as `{:binary, bin}` to tell them apart from
strings. More in the [Zero copy guide](guides/zero_copy.md).

## Precompiled builds

Set `LORAX_PRECOMPILED=1` in the environment, or `config :lorax, :precompiled, true`, to
download a precompiled NIF with [RustlerPrecompiled](https://hex.pm/packages/rustler_precompiled)
instead of compiling. Set `LORAX_BUILD=1` to force a local build anyway. Precompiled artifacts
are published as GitHub release assets by the release workflow, and their checksums are
shipped in `checksum-Elixir.Lorax.Native.exs`.

## Versioning

Lorax versions are independent of Loro's. Each release states the Loro version it tracks;
this one tracks loro 1.21.2. Exported data follows Loro's own encoding, which is
compatible across Loro releases of the same format version.

## License

MIT, see the LICENSE file.
