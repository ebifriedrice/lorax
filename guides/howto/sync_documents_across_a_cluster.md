# How to sync documents across a cluster

Copies of a document that share an id and a `:pg` scope keep each other up to date: every
change is sent to the other copies, and copies that miss something catch up. This guide shows
how to turn it on across nodes, how to keep a document local, and what to expect from
partitions.

## What you need

Documents find each other through an OTP `:pg` scope, a process group registry that spans
connected nodes. Two things must be true:

  * the nodes are connected with Erlang distribution (`libcluster`, `Node.connect/1`,
    releases with `RELEASE_DISTRIBUTION`, whatever your deployment uses);
  * the instances on the nodes use the same scope name.

Each instance starts the scope for itself, named after the instance. For nodes that run
the same instance name that is already the same scope, so this is all it takes on every node:

```text
children = [{Lorax, name: MyApp.Lorax}]
```

Open the same document id on two nodes and edit on either:

```text
iex(a@host)> {:ok, doc} = Lorax.open(MyApp.Lorax, "shared")
iex(b@host)> {:ok, doc} = Lorax.open(MyApp.Lorax, "shared")

iex(a@host)> Lorax.Document.edit(doc, fn d -> ... end)
iex(b@host)> Lorax.Document.value(doc)
```

Each node writes the updates it receives to its own storage. Storage is not shared, and does
not need to be.

## Try it in one node

Two instances that share a `:scope` behave like two nodes, which makes the behaviour easy to
explore in a shell:

```elixir
{:ok, _} = Lorax.start_link(name: NodeA, scope: :howto_cluster)
{:ok, _} = Lorax.start_link(name: NodeB, scope: :howto_cluster)

{:ok, a} = Lorax.open(NodeA, "shared")
{:ok, b} = Lorax.open(NodeB, "shared")
:ok = Lorax.Document.subscribe(b)

Lorax.Document.edit(a, fn d ->
  {:ok, list} = Lorax.Doc.get_list(d, "items")
  :ok = Lorax.List.push(list, "from a")
end)

receive do
  {:lorax, "shared", %Lorax.Event{by: by}} -> by
after
  1000 -> :timeout
end
#=> :import

Lorax.Document.value(b)
#=> %{"items" => ["from a"]}
Lorax.Document.stats(a).peers
#=> 1
```

`stats/1` reports how many other copies the document currently sees.

## Use a scope you manage

An instance starts its scope unless it is already running. To control the scope yourself, for
example to share one scope between several instances that have different names or storages,
start it in your supervision tree before the instances and tell them not to start it:

```text
children = [
  %{id: :lorax_pg, start: {:pg, :start_link, [:my_app_lorax]}},
  {Lorax, name: MyApp.Lorax, scope: :my_app_lorax, start_scope: false},
  {Lorax, name: MyApp.Archive, scope: :my_app_lorax, start_scope: false}
]
```

Instances in one scope that open the same document id sync with each other, wherever they run.

## Keep a document local

`cluster: false` keeps a document out of the group. It neither sends nor receives updates, and
a copy elsewhere never learns about it:

```elixir
{:ok, private} = Lorax.open(NodeA, "scratch", cluster: false)
Lorax.Document.stats(private).peers
#=> 0
```

## What happens when the network fails

Updates are sent as plain messages, so a message can be lost while nodes are disconnected.
Three mechanisms bring the copies back together, and all of them compare version vectors, so
they transfer only what the other side lacks:

  * When a copy joins a group, and when pg tells a copy that a new peer joined, it announces
    its version. Reconnecting nodes trigger this, because pg merges the groups of nodes that
    connect.
  * Every `:sync_interval` (30 seconds by default) each copy announces its version to its
    peers, which repairs anything the first mechanism missed.
  * An update that arrives with missing dependencies is held by Loro as pending, and the copy
    announces its version at once to ask for what is missing.

During a partition both sides keep accepting edits. When they meet, both sets of edits are
merged by the CRDT, with no conflict to resolve. Make the interval shorter if you want faster
repair at the price of more messages, or `:infinity` to rely on the other two mechanisms:

```elixir
{:ok, tight} = Lorax.open(NodeA, "tight", sync_interval: :timer.seconds(5))
```

## Watch it

The telemetry event `[:lorax, :sync, :update_received]` fires for each update a copy receives
from a peer, and `[:lorax, :storage, :append]` for each write. Attach handlers to count them or
to alert when a document stops receiving; see `Lorax.Telemetry`.

## Things to know

  * Peer ids are random per process start by default. Fix `peer_id:` only when exactly one
    process in the cluster ever edits under it.
  * The copies write their own storage independently, so a document deleted with
    `Lorax.delete/2` on one node comes back if another node still has a copy open, as that
    copy shares its state with the next one that opens.
  * Messages carry whole updates, so a document edited with very large single changes sends
    large messages between nodes. The distribution buffer is the limit to watch.
