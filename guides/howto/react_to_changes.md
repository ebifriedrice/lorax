# How to react to changes

Lorax delivers changes to a process as messages. This guide shows how to subscribe to a whole
document or to part of it, how to read the messages, and how to stop.

The examples use this document:

```elixir
doc = Lorax.new_doc(peer_id: 1)
{:ok, map} = Lorax.Doc.get_map(doc, "root")
{:ok, text} = Lorax.Doc.get_text(doc, "body")
```

## Subscribe to every change of a document

Subscribe the current process, edit, commit and receive. Events are sent after a commit, an
import or a checkout, and arrive asynchronously, so use `receive` with a timeout:

```elixir
{:ok, sub} = Lorax.Events.subscribe(doc)

:ok = Lorax.Map.put(map, "k", "v")
:ok = Lorax.Doc.commit(doc, origin: "demo")

receive do
  {:lorax_event, id, %Lorax.Event{by: by, origin: origin, events: events}} when id == sub.id ->
    {by, origin, events}
after
  1000 -> :timeout
end
#=> {:local, "demo", [%{target: "cid:root-root:Map", path: ["root"], diff: {:map, %{"k" => "v"}}}]}
```

`by` is `:local`, `:import` or `:checkout`, and `origin` is whatever you passed to `commit/2`
or `import/3`. Each entry of `events` names a container and carries a diff; the diff shapes
are listed under `t:Lorax.Event.diff/0`.

## Subscribe to one container

To hear about a single container and its descendants, pass the container, or its id and the
document:

```elixir
{:ok, text_sub} = Lorax.Events.subscribe(text)
{:ok, _by_id} = Lorax.Events.subscribe(doc, "cid:root-body:Text", self())

:ok = Lorax.Text.insert(text, 0, "hello")
:ok = Lorax.Doc.commit(doc)

receive do
  {:lorax_event, id, %Lorax.Event{events: [%{diff: diff}]}} when id == text_sub.id -> diff
after
  1000 -> :timeout
end
#=> {:text, [%{insert: "hello"}]}
```

The second subscription receives the same event, tagged with its own id. Changes to other
containers, such as the map, are not delivered to these subscriptions.

## Filter by container in your handler

When you subscribe to a document but care about some containers, match on `target` in the
event:

```elixir
:ok = Lorax.Map.put(map, "n", 1)
:ok = Lorax.Text.insert(text, 0, "x")
:ok = Lorax.Doc.commit(doc)

changed =
  receive do
    {:lorax_event, id, %Lorax.Event{events: events}} when id == sub.id ->
      for %{target: target, diff: {:text, _}} <- events, do: target
  after
    1000 -> :timeout
  end

changed
#=> ["cid:root-body:Text"]
```

## Re-run a query when it may have changed

`Lorax.Events.subscribe_jsonpath/3` sends `{:lorax_jsonpath, id}` when a change might affect a
JSONPath query. The message has no payload, so run the query again:

```elixir
{:ok, query_sub} = Lorax.Events.subscribe_jsonpath(doc, "$.root.k")
:ok = Lorax.Map.put(map, "k", "w")
:ok = Lorax.Doc.commit(doc)

receive do
  {:lorax_jsonpath, id} when id == query_sub.id -> Lorax.Doc.jsonpath!(doc, "$.root.k")
after
  1000 -> :timeout
end
#=> ["w"]
```

The message may also arrive when the result turns out to be unchanged.

## Stop listening

A subscription lasts until you call `Lorax.Events.unsubscribe/1` or the receiving process
exits. Dropping the returned struct does nothing, so `{:ok, _} = Lorax.Events.subscribe(doc)`
is a valid way to subscribe for the life of the process. Unsubscribe when you want to stop
early:

```elixir
Lorax.Events.alive?(sub)
#=> true
:ok = Lorax.Events.unsubscribe(sub)
Lorax.Events.alive?(sub)
#=> false
:ok = Lorax.Events.unsubscribe(sub)
```

Messages that were already queued before you unsubscribed can still arrive, so flush them if
you need a clean mailbox.

## Subscribe on behalf of another process

Every subscribe function takes a pid as its last argument. The messages go to that process
and the subscription ends when it exits:

```elixir
parent = self()

receiver =
  spawn(fn ->
    receive do
      {:lorax_event, _id, %Lorax.Event{by: by}} -> send(parent, {:got, by})
    end
  end)

{:ok, _} = Lorax.Events.subscribe(doc, receiver)
:ok = Lorax.Map.put(map, "k", "x")
:ok = Lorax.Doc.commit(doc)

receive do
  {:got, by} -> by
after
  1000 -> :timeout
end
#=> :local
```

Subscribing a process that is already dead returns
`{:error, %Lorax.Error{kind: :invalid_argument}}`:

```elixir
dead = spawn(fn -> :ok end)
ref = Process.monitor(dead)
receive do: ({:DOWN, ^ref, _, _, _} -> :ok)

{:error, %Lorax.Error{kind: kind}} = Lorax.Events.subscribe(doc, dead)
kind
#=> :invalid_argument
```

For the reasoning behind these rules see
[Event delivery and subscription lifetime](../explanation/event_delivery_and_lifetime.md). The
message formats are tabulated in `Lorax.Events`.
