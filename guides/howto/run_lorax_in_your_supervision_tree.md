# How to run Lorax in your supervision tree

Lorax runs documents as processes under an instance, a supervisor you add to your own tree. It
needs no configuration to start; this guide shows the options you will want in a real
application.

## Add the instance

`Lorax` is a child specification, so add it to the children of your application, or of any
supervisor that starts before the code that opens documents:

```elixir
defmodule MyApp.Application do
  use Application

  @impl true
  def start(_type, _args) do
    children = [
      {Lorax, name: MyApp.Lorax}
    ]

    Supervisor.start_link(children, strategy: :one_for_one, name: MyApp.Supervisor)
  end
end
```

The name is an atom that identifies the instance in every call. Several instances can run on
one node, for example one per tenant or one with different storage; each has its own documents
and its own processes.

Try it without an application, in a shell or a script:

```elixir
{:ok, _} = Supervisor.start_link([{Lorax, name: MyApp.Lorax}], strategy: :one_for_one)
{:ok, doc} = Lorax.open(MyApp.Lorax, "welcome")

Lorax.Document.edit(doc, fn d ->
  {:ok, map} = Lorax.Doc.get_map(d, "page")
  :ok = Lorax.Map.put(map, "title", "Hello")
end)

Lorax.Document.value(doc)
#=> %{"page" => %{"title" => "Hello"}}
```

## Choose a storage

Without a `:storage` option documents live in memory. Pass a `{module, options}` tuple to keep
them. The file adapter needs a directory:

```elixir
dir = Path.join(System.tmp_dir!(), "lorax-howto-tree")
File.rm_rf!(dir)

children = [
  {Lorax, name: MyApp.FileLorax, storage: {Lorax.Storage.File, dir: dir}}
]

{:ok, _} = Supervisor.start_link(children, strategy: :one_for_one)
{:ok, doc} = Lorax.open(MyApp.FileLorax, "welcome")
```

For production data prefer [RocksDB](persist_documents_with_rocksdb.md). To write your own,
see [How to write a storage adapter](write_a_storage_adapter.md).

## Set defaults for the instance

The `:document` and `:presence` options of the instance become the defaults of every document
and presence server it starts. A call to `Lorax.open/3` still overrides them:

```elixir
children = [
  {Lorax,
   name: MyApp.TunedLorax,
   document: [idle_timeout: :timer.minutes(30), compact_every: 200, durability: :sync],
   presence: [sweep_interval: 2_000]}
]

{:ok, _} = Supervisor.start_link(children, strategy: :one_for_one)
{:ok, doc} = Lorax.open(MyApp.TunedLorax, "small-and-careful", compact_every: 50)
Lorax.Document.stats(doc).since_compact
#=> 0
```

The options and their defaults are listed in `Lorax.Document` and `Lorax.Config`. Defaults for
all instances can be set in `config/runtime.exs` under the `:instance`, `:document` and
`:presence` keys of the `:lorax` application.

## Open documents when you need them

You do not start documents in the supervision tree. Call `Lorax.open/3` where you need one, for
example when a user joins a channel, and let it stop by itself: a document with no subscribers
compacts and exits after `:idle_timeout` and is loaded again by the next `open`. Several
callers opening the same id at once get the same process.

Documents are `:transient` children of the instance. If one crashes, the instance restarts it
and it reloads from the storage, losing no acknowledged edit. Subscribers of the crashed
process are not carried over; they see their monitor fire and subscribe to the new pid, which
`Lorax.whereis/2` returns.

## Stop cleanly

Stopping the instance, or the application, stops the documents first and then the storage, and
every document writes a final snapshot on the way out. Each document gets 30 seconds for it,
and the instance supervisor itself waits for its children as long as it takes, so a node with
thousands of large documents shuts down slowly rather than losing a snapshot. Give the
supervisor above the instance a generous `:shutdown` if you run so many that this matters. A
killed VM skips the snapshot but loses nothing that was acknowledged, since every update was
appended when it was made; the next load simply replays more of the log.
