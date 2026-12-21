# A shared document across processes

In this tutorial you will run documents as supervised processes, edit them, watch the changes
arrive as messages, and make two independent copies converge. The copies live in two Lorax
instances inside one shell; on two nodes the steps are the same. It builds on
[Your first collaborative document](first_collaborative_document.md), so do that one first.

Open `iex -S mix` in your project and paste each block as you reach it. If you want to see how
the pieces underneath work, the low-level handles are described in `Lorax.Doc` and
[How to sync two peers](../howto/sync_two_peers.md); this tutorial uses the process layer that
is built on them.

## Step 1: start an instance

An instance is a supervisor that runs your documents. In an application it goes in the
supervision tree, as shown in
[How to run Lorax in your supervision tree](../howto/run_lorax_in_your_supervision_tree.md).
In the shell, start one by hand. Giving it a `:scope` lets us connect a second instance to it
in a moment:

```elixir
{:ok, _} = Lorax.start_link(name: Alpha, scope: :tutorial)
```

Nothing else is configured. Documents are kept in memory until you choose a storage.

## Step 2: open a document and edit it

`Lorax.open/3` starts the process of a document, or finds it if it is already running, and
returns its pid:

```elixir
{:ok, ann} = Lorax.open(Alpha, "story")
```

Edits are functions that run inside the document process. The function receives the
`Lorax.Doc`, and when it returns the changes are committed:

```elixir
Lorax.Document.edit(ann, fn doc ->
  {:ok, text} = Lorax.Doc.get_text(doc, "body")
  :ok = Lorax.Text.insert(text, 0, "Hello from Ann.")
end)
#=> :ok

Lorax.Document.value(ann)
#=> %{"body" => "Hello from Ann."}
```

`edit/3` returns whatever your function returns, so it can hand back a value computed from
the document.

## Step 3: watch the changes

Subscribe the shell to the document. From now on it receives a
`{:lorax, doc_id, %Lorax.Event{}}` message for every change:

```elixir
:ok = Lorax.Document.subscribe(ann)

Lorax.Document.edit(ann, fn doc ->
  {:ok, text} = Lorax.Doc.get_text(doc, "body")
  :ok = Lorax.Text.insert(text, 15, " Welcome.")
end)

receive do
  {:lorax, "story", %Lorax.Event{by: by}} -> by
after
  1000 -> :timeout
end
#=> :local
```

Events are delivered asynchronously, shortly after the edit returns, so the shell waits for
them with `receive` instead of assuming they are already in its mailbox.

## Step 4: close the document and open it again

Closing a document writes a snapshot to its storage and stops the process. Opening it again
loads it back:

```elixir
:ok = Lorax.close(Alpha, "story")
Lorax.whereis(Alpha, "story")
#=> nil

{:ok, ann} = Lorax.open(Alpha, "story")
Lorax.Document.value(ann)
#=> %{"body" => "Hello from Ann. Welcome."}
```

The new process is a new document server, so the shell subscribes to it again:

```elixir
:ok = Lorax.Document.subscribe(ann)
```

The default storage lives in memory, so this survives closing but not stopping the instance.
[How to persist documents with RocksDB](../howto/persist_documents_with_rocksdb.md) shows how to
make it survive everything.

## Step 5: add a second copy

Start another instance that shares the scope of the first. Instances that share a scope find
each other's copies of a document by its id:

```elixir
{:ok, _} = Lorax.start_link(name: Beta, scope: :tutorial)
{:ok, ben} = Lorax.open(Beta, "story")
```

Ben's copy has just been created empty, and it asked the other copies of "story" for what it
lacked. Subscribe to it and the shell sees the catch-up arrive as an import:

```elixir
:ok = Lorax.Document.subscribe(ben)

receive do
  {:lorax, "story", %Lorax.Event{by: by}} -> by
after
  1000 -> :timeout
end
#=> :import

Lorax.Document.value(ben)
#=> %{"body" => "Hello from Ann. Welcome."}

:ok = Lorax.Document.unsubscribe(ben)
```

## Step 6: edit from the other side

Ben appends a sentence. Ann's copy receives it, announces it to her subscriber as an import,
and persists it:

```elixir
Lorax.Document.edit(ben, fn doc ->
  {:ok, text} = Lorax.Doc.get_text(doc, "body")
  :ok = Lorax.Text.insert(text, Lorax.Text.length(text), " Hi, Ben here.")
end)

receive do
  {:lorax, "story", %Lorax.Event{by: by}} -> by
after
  1000 -> :timeout
end
#=> :import

Lorax.Document.value(ann)
#=> %{"body" => "Hello from Ann. Welcome. Hi, Ben here."}
```

Both copies hold the same document now, and each wrote what it received to its own storage.

## Step 7: stop an instance

Stop Beta. Ann keeps working:

```elixir
Supervisor.stop(Beta)

Lorax.Document.edit(ann, fn doc ->
  {:ok, text} = Lorax.Doc.get_text(doc, "body")
  :ok = Lorax.Text.insert(text, 0, ">> ")
end)

Lorax.Document.value(ann)
#=> %{"body" => ">> Hello from Ann. Welcome. Hi, Ben here."}
```

You now have documents that are processes: they load themselves, persist every change, tell
subscribers what happened and converge with their copies. To put the copies on different
machines, connect the nodes with Erlang distribution and start the instances with the same
`:scope`; see [How to sync documents across a cluster](../howto/sync_documents_across_a_cluster.md).
The design behind it is explained in
[Processes, storage and sync](../explanation/processes_storage_and_sync.md).
