# How to use Lorax with Phoenix channels

This guide shows one way to connect browsers to Lorax documents through a Phoenix channel. The
code is **illustrative**: Lorax does not depend on Phoenix, and the snippets were not compiled
against a Phoenix application. Treat them as a starting point and adapt the names to your
project.

The shape is simple. The channel opens the document for its topic, forwards the binaries that
clients send to `Lorax.Document.apply_update/3`, and pushes the binaries that other parties
produce to its client. Clients use the Loro JavaScript library, whose binary updates and
snapshots are the same format as Lorax's.

## The channel

```text
defmodule MyAppWeb.DocChannel do
  use MyAppWeb, :channel

  @impl true
  def join("doc:" <> id, _params, socket) do
    {:ok, doc} = Lorax.open(MyApp.Lorax, id)
    :ok = Lorax.Document.subscribe(doc)
    {:ok, snapshot} = Lorax.Document.export(doc)

    socket = assign(socket, doc: doc, doc_id: id)
    {:ok, %{snapshot: Base.encode64(snapshot)}, socket}
  end

  @impl true
  def handle_in("update", %{"update" => encoded}, socket) do
    update = Base.decode64!(encoded)

    case Lorax.Document.apply_update(socket.assigns.doc, update, origin: "client:" <> socket.id) do
      {:ok, _status} -> {:reply, :ok, socket}
      {:error, _} -> {:reply, {:error, %{reason: "invalid update"}}, socket}
    end
  end
end
```

Joining returns a snapshot, which the client imports. Updates from the client are imported by
the document process, which stores them, tells the other copies in the cluster and notifies
subscribers.

## Forwarding other changes to the client

A subscription delivers `%Lorax.Event{}` messages, which describe changes for your Elixir
code, not the binary updates a client needs. To push binaries, send the update itself. The
simplest way is to export the delta since the version the channel last sent:

```text
  @impl true
  def handle_info({:lorax, _id, %Lorax.Event{origin: "client:" <> sender}}, socket)
      when sender == socket.id do
    {:noreply, socket}
  end

  def handle_info({:lorax, _id, %Lorax.Event{}}, socket) do
    since = Map.get(socket.assigns, :sent_version, %{})
    {:ok, update} = Lorax.Document.export(socket.assigns.doc, {:updates, since})
    push(socket, "update", %{update: Base.encode64(update)})
    {:noreply, assign(socket, :sent_version, Lorax.Document.version(socket.assigns.doc))}
  end
end
```

The first clause ignores the echo of the client's own update. Exporting `{:updates, since}`
sends only what the client lacks; Loro makes importing the same operations twice harmless, so
an occasional duplicate costs bytes and not correctness.

## Server-side edits

Anything else in your application edits the same document through `Lorax.Document.edit/3`.
The subscribed channels see it as an event and push the delta:

```text
Lorax.Document.edit(doc, fn d ->
  {:ok, map} = Lorax.Doc.get_map(d, "meta")
  :ok = Lorax.Map.put(map, "published", true)
end)
```

## Presence

Use `Lorax.Presence` for cursors and who is online, with the channel process as the owner so
that entries vanish with the connection:

```text
  @impl true
  def handle_in("presence", %{"state" => state}, socket) do
    {:ok, room} = Lorax.Presence.open(MyApp.Lorax, socket.assigns.doc_id)
    Lorax.Presence.put(room, socket.id, state, owner: self())
    {:noreply, socket}
  end
```

Subscribe the channel to the presence server to push `{:lorax_presence, topic, change}`
messages to the client in the same way as above. See
[How to build presence with Lorax.Presence](build_presence_with_lorax_presence.md).

## Authorization and limits

Lorax does not authorize anything: decide in `join/3` who may open which document, and in
`handle_in/3` who may write. Limit the size of the updates you accept, and set a memory budget
with the `:memory_budget` option of `Lorax.open/3` so that a hostile client cannot make a
document grow without bound; see [How to bound memory and spill to disk](bound_memory_and_spill_to_disk.md).
