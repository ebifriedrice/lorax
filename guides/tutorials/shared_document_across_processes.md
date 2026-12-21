# A shared document across processes

In this tutorial you will build a small `GenServer` that owns one peer of a shared document.
Two of them will relay their edits to each other as messages, and a third process, your
shell, will watch the changes arrive. It builds on
[Your first collaborative document](first_collaborative_document.html), so do that one first.

Open `iex -S mix` in your project and paste each block as you reach it. Steps 1 to 3 each
show the complete `Peer` module, growing by a little each time; pasting a new version
replaces the previous one.

## Step 1: a process that owns a document

The peer creates a document with the given peer id, and hands out its text container on
request:

```elixir
defmodule Peer do
  use GenServer

  def start_link(name, peer_id, observer) do
    GenServer.start_link(__MODULE__, {name, peer_id, observer})
  end

  def insert(peer, pos, string), do: GenServer.call(peer, {:insert, pos, string})
  def text(peer), do: GenServer.call(peer, :text)

  @impl true
  def init({name, peer_id, observer}) do
    doc = Lorax.new_doc(peer_id: peer_id)
    {:ok, text} = Lorax.Doc.get_text(doc, "body")
    {:ok, %{name: name, doc: doc, text: text, observer: observer, links: []}}
  end

  @impl true
  def handle_call({:insert, pos, string}, _from, state) do
    :ok = Lorax.Text.insert(state.text, pos, string)
    :ok = Lorax.Doc.commit(state.doc)
    {:reply, :ok, state}
  end

  def handle_call(:text, _from, state) do
    {:reply, Lorax.Text.to_string(state.text), state}
  end
end
```

Try it out:

```elixir
{:ok, solo} = Peer.start_link(:solo, 9, self())
:ok = Peer.insert(solo, 0, "Hi")
Peer.text(solo)
#=> "Hi"
```

## Step 2: relay local updates

Make the peer subscribe to its own document's local updates. The subscription belongs to
the peer process, so it is released automatically when the peer stops. Each time the peer
commits, Lorax sends it a `{:lorax_local_update, id, binary}` message; the peer forwards the
binary to the peers it is linked to, and imports binaries it receives from others. This version
adds `connect/2`, the subscription in `init/1` and two `handle_info/2` clauses:

```elixir
defmodule Peer do
  use GenServer

  def start_link(name, peer_id, observer) do
    GenServer.start_link(__MODULE__, {name, peer_id, observer})
  end

  def insert(peer, pos, string), do: GenServer.call(peer, {:insert, pos, string})
  def text(peer), do: GenServer.call(peer, :text)
  def connect(peer, other), do: GenServer.call(peer, {:connect, other})

  @impl true
  def init({name, peer_id, observer}) do
    doc = Lorax.new_doc(peer_id: peer_id)
    {:ok, text} = Lorax.Doc.get_text(doc, "body")
    {:ok, _sub} = Lorax.Events.subscribe_local_update(doc)
    {:ok, %{name: name, doc: doc, text: text, observer: observer, links: []}}
  end

  @impl true
  def handle_call({:insert, pos, string}, _from, state) do
    :ok = Lorax.Text.insert(state.text, pos, string)
    :ok = Lorax.Doc.commit(state.doc)
    {:reply, :ok, state}
  end

  def handle_call(:text, _from, state) do
    {:reply, Lorax.Text.to_string(state.text), state}
  end

  def handle_call({:connect, other}, _from, state) do
    {:reply, :ok, %{state | links: [other | state.links]}}
  end

  @impl true
  def handle_info({:lorax_local_update, _id, update}, state) do
    for link <- state.links, do: send(link, {:remote_update, update})
    {:noreply, state}
  end

  def handle_info({:remote_update, update}, state) do
    {:ok, _status} = Lorax.Doc.import(state.doc, update)
    {:noreply, state}
  end
end
```

Local updates are only produced by local commits, so an imported update is not sent back to
where it came from.

## Step 3: observe the changes

Subscribe to every change of the document too, and tell the observer about each one. Event
messages are `{:lorax_event, id, %Lorax.Event{}}`, where `by` says whether the change came
from a local commit or from an import. The new line in `init/1` and the new
`handle_info/2` clause are at the end of this version:

```elixir
defmodule Peer do
  use GenServer

  def start_link(name, peer_id, observer) do
    GenServer.start_link(__MODULE__, {name, peer_id, observer})
  end

  def insert(peer, pos, string), do: GenServer.call(peer, {:insert, pos, string})
  def text(peer), do: GenServer.call(peer, :text)
  def connect(peer, other), do: GenServer.call(peer, {:connect, other})

  @impl true
  def init({name, peer_id, observer}) do
    doc = Lorax.new_doc(peer_id: peer_id)
    {:ok, text} = Lorax.Doc.get_text(doc, "body")
    {:ok, _sub} = Lorax.Events.subscribe_local_update(doc)
    {:ok, _sub} = Lorax.Events.subscribe(doc)
    {:ok, %{name: name, doc: doc, text: text, observer: observer, links: []}}
  end

  @impl true
  def handle_call({:insert, pos, string}, _from, state) do
    :ok = Lorax.Text.insert(state.text, pos, string)
    :ok = Lorax.Doc.commit(state.doc)
    {:reply, :ok, state}
  end

  def handle_call(:text, _from, state) do
    {:reply, Lorax.Text.to_string(state.text), state}
  end

  def handle_call({:connect, other}, _from, state) do
    {:reply, :ok, %{state | links: [other | state.links]}}
  end

  @impl true
  def handle_info({:lorax_local_update, _id, update}, state) do
    for link <- state.links, do: send(link, {:remote_update, update})
    {:noreply, state}
  end

  def handle_info({:remote_update, update}, state) do
    {:ok, _status} = Lorax.Doc.import(state.doc, update)
    {:noreply, state}
  end

  def handle_info({:lorax_event, _id, %Lorax.Event{by: by}}, state) do
    send(state.observer, {:changed, state.name, by})
    {:noreply, state}
  end
end
```

## Step 4: start two peers and link them

Start two peers that report to the current process, and link them in both directions:

```elixir
{:ok, ann} = Peer.start_link(:ann, 1, self())
{:ok, ben} = Peer.start_link(:ben, 2, self())
:ok = Peer.connect(ann, ben)
:ok = Peer.connect(ben, ann)
```

## Step 5: edit and watch

Ann types a sentence. The observer sees her own change first, then Ben's copy being updated
by an import:

```elixir
:ok = Peer.insert(ann, 0, "Hello from Ann.")

receive do
  {:changed, :ann, by} -> by
after
  1000 -> :timeout
end
#=> :local

receive do
  {:changed, :ben, by} -> by
after
  1000 -> :timeout
end
#=> :import

Peer.text(ben)
#=> "Hello from Ann."
```

Notice the `receive`: events are delivered asynchronously, shortly after the commit returns,
so you wait for them instead of assuming they are already in the mailbox.

## Step 6: edit from the other side

Now Ben appends to the text, and Ann receives it:

```elixir
:ok = Peer.insert(ben, 15, " Hi, Ben here.")

receive do
  {:changed, :ann, :import} -> :ann_updated
after
  1000 -> :timeout
end
#=> :ann_updated

Peer.text(ann)
#=> "Hello from Ann. Hi, Ben here."
Peer.text(ben)
#=> "Hello from Ann. Hi, Ben here."
```

## Step 7: stop a peer

Stop Ann. Her subscriptions end with her process, with nothing for you to clean up, and Ben
keeps working:

```elixir
GenServer.stop(ann)
:ok = Peer.insert(ben, 0, ">> ")
Peer.text(ben)
#=> ">> Hello from Ann. Hi, Ben here."
```

You now have two processes that each own a replica, stream their edits to each other as
plain messages and learn about every change through events. Swapping the `send/2` in
`handle_info({:lorax_local_update, ...})` for a socket, a Phoenix channel or a distributed
Erlang message is all it takes to put the peers on different machines.
