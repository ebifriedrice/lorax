# Lorax

Elixir bindings for [Loro](https://loro.dev), a high-performance CRDT library, built on
[Rustler](https://github.com/rusterlium/rustler). Lorax gives you conflict-free replicated
documents made of maps, lists, movable lists, rich text, trees and counters, with history,
time travel, undo, change events and ephemeral presence state, and moves large binaries across
the NIF boundary without copying. It tracks **loro 1.21.2**.

## Installation

```elixir
def deps do
  [
    {:lorax, github: "ebifriedrice/lorax"}
  ]
end
```

Lorax is an internal library and is not published to Hex. It depends on the Enma-Studios fork of
erlang-rocksdb for its RocksDB storage; the build downloads the prebuilt NIF by default, see
[How to persist documents with RocksDB](guides/howto/persist_documents_with_rocksdb.md).

The native library is compiled from source by default, which needs a Rust toolchain. To
download a precompiled library instead, see
[How to build and ship precompiled NIFs](guides/howto/ship_precompiled_nifs.md).

## A taste

Documents run as supervised processes that load themselves, persist every change and sync with
their copies in the cluster. Add an instance to your supervision tree, with no configuration or
with a storage:

```elixir
children = [
  {Lorax, name: MyApp.Lorax, storage: {Lorax.Storage.RocksDB, path: "/var/lib/myapp/lorax"}}
]
```

then open documents by id, edit them, and subscribe to what changes:

```elixir
{:ok, doc} = Lorax.open(MyApp.Lorax, "notes/1")
:ok = Lorax.Document.subscribe(doc)

Lorax.Document.edit(doc, fn d ->
  {:ok, text} = Lorax.Doc.get_text(d, "body")
  Lorax.Text.insert(text, 0, "Hello, world")
end)

Lorax.Document.value(doc)
#=> %{"body" => "Hello, world"}
# and the process receives {:lorax, "notes/1", %Lorax.Event{}}
```

Underneath is the low-level API, where you hold the handles yourself and move the updates
between peers:

```elixir
a = Lorax.new_doc()
b = Lorax.new_doc()

{:ok, text} = Lorax.Doc.get_text(a, "body")
:ok = Lorax.Text.insert(text, 0, "Hello, world")
:ok = Lorax.Doc.commit(a)

Lorax.Doc.import!(b, Lorax.Doc.export!(a))
Lorax.Doc.get_deep_value(b)
#=> %{"body" => "Hello, world"}
```

## Documentation

The documentation follows the [Diátaxis](https://diataxis.fr/) framework.

  * **Tutorials** teach by doing. Start with
    [Your first collaborative document](guides/tutorials/first_collaborative_document.md),
    then run documents as processes in
    [A shared document across processes](guides/tutorials/shared_document_across_processes.md).
  * **How-to guides** solve a specific problem, for example
    [How to sync two peers](guides/howto/sync_two_peers.md),
    [How to persist and restore a document](guides/howto/persist_and_restore.md) and
    [How to react to changes](guides/howto/react_to_changes.md),
    [How to bound memory and spill to disk](guides/howto/bound_memory_and_spill_to_disk.md) and
    [How to configure Lorax](guides/howto/configure_lorax.md),
    [How to run Lorax in your supervision tree](guides/howto/run_lorax_in_your_supervision_tree.md),
    [How to persist documents with RocksDB](guides/howto/persist_documents_with_rocksdb.md),
    [How to sync documents across a cluster](guides/howto/sync_documents_across_a_cluster.md) and
    [How to build presence with Lorax.Presence](guides/howto/build_presence_with_lorax_presence.md).
    All of them are listed in the "How-to guides" section of the documentation.
  * **Reference** is the API documentation of each module, generated with `mix docs`, starting
    with `Lorax` and `Lorax.Doc`.
  * **Explanation** discusses the ideas behind the library:
    [CRDTs and the Loro model in Lorax](guides/explanation/crdts_and_the_loro_model.md),
    [Zero copy across the NIF boundary](guides/explanation/zero_copy_across_the_nif_boundary.md),
    [Event delivery and subscription lifetime](guides/explanation/event_delivery_and_lifetime.md),
    [Scheduling and concurrency](guides/explanation/scheduling_and_concurrency.md) and
    [Processes, storage and sync](guides/explanation/processes_storage_and_sync.md).

## Versioning

Lorax versions are independent of Loro's. Each release states the Loro version it tracks.
Exported data follows Loro's own encoding.

## License

MIT, see the LICENSE file.
