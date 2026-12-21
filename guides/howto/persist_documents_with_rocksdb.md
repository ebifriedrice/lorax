# How to persist documents with RocksDB

RocksDB is the storage for documents that change often: it turns the stream of small updates a
document produces into sequential writes, compresses them and removes the ones a snapshot
covers in the background. This guide adds it to an instance.

## Add the dependency

Lorax is an internal library and RocksDB comes from the Enma-Studios fork of erlang-rocksdb. Lorax
already depends on it, so a project that depends on Lorax needs nothing more. A project that
uses the adapter and wants to pin the fork itself declares:

```elixir
{:rocksdb, git: "https://github.com/Enma-Studios/erlang-rocksdb.git", tag: "v3.2.0"}
```

Compiling RocksDB takes tens of minutes. By default Lorax's build asks the fork for its
prebuilt NIF, a download of a few seconds for Linux and macOS on x86_64 and aarch64 and OTP 26
to 29, checked against a checksum. Set `ERLANG_ROCKSDB_PREBUILT=0` in the environment to build
from source instead, which needs `cmake` and a C++20 compiler. On a platform without a
prebuilt asset the download fails and you must do that. The prebuilt library is chosen for the
OTP major that compiles it, so after switching to another major run
`mix deps.clean rocksdb --build` before compiling again.

## Use it as the storage

Give the instance a directory. It is created if missing, and it must not be shared with another
running instance or another OS process:

```elixir
path = Path.join(System.tmp_dir!(), "lorax-howto-rocksdb")
File.rm_rf!(path)

children = [
  {Lorax, name: MyApp.Lorax, storage: {Lorax.Storage.RocksDB, path: path}}
]

{:ok, sup} = Supervisor.start_link(children, strategy: :one_for_one)
{:ok, doc} = Lorax.open(MyApp.Lorax, "notes/1", durability: :sync)

Lorax.Document.edit(doc, fn d ->
  {:ok, text} = Lorax.Doc.get_text(d, "body")
  :ok = Lorax.Text.insert(text, 0, "kept on disk")
end)
```

Stop the whole tree and start it again, and the document is there:

```elixir
:ok = Supervisor.stop(sup)

{:ok, _} = Supervisor.start_link(children, strategy: :one_for_one)
{:ok, doc} = Lorax.open(MyApp.Lorax, "notes/1")
Lorax.Document.value(doc)
#=> %{"body" => "kept on disk"}
```

The same can be set for every instance in `config/runtime.exs`:

```elixir
config :lorax,
  instance: [storage: {Lorax.Storage.RocksDB, path: System.fetch_env!("LORAX_DB_PATH")}]
```

## Choose a durability

`durability: :buffered`, the default, hands each write to the operating system. It survives a
crash of the VM, and loses the last moments on a power failure or a kernel panic. `:sync`
waits until the write-ahead log is on disk before `Lorax.Document.edit/3` returns. It costs a
disk flush per edit, so use it for documents that must not lose an acknowledged edit, and set
it per document or in the `:document` defaults.

## Tune it

The adapter has defaults for churn: LZ4 for the upper levels, Zstandard at the bottom, 64 MiB
memtables. Change them in the storage options, which are validated when the instance starts:

```elixir
storage =
  {Lorax.Storage.RocksDB,
   path: Path.join(System.tmp_dir!(), "lorax-howto-rocksdb-tuned"),
   compression: :zstd,
   write_buffer_size: 16 * 1024 * 1024,
   db_options: [max_background_jobs: 4],
   cf_options: [level_compaction_dynamic_level_bytes: true]}

{:ok, _} = Supervisor.start_link([{Lorax, name: MyApp.TunedRocks, storage: storage}], strategy: :one_for_one)
```

`:db_options` and `:cf_options` are passed to `:rocksdb.open/3` after the defaults, so anything
the bindings accept can be set. How often documents are compacted is a document option,
`:compact_every`, not a RocksDB one; see
[Processes, storage and sync](../explanation/processes_storage_and_sync.md) for how the key
layout makes both loading and compaction cheap.

## Back it up

The database is a normal RocksDB directory. Take backups with RocksDB's checkpoint or backup
engine while the instance runs, or copy the directory while it is stopped. A restored
directory is opened by the same storage options.
