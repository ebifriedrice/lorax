# Events

Loro emits events when a transaction commits, when updates are imported and when the document
is checked out. `Lorax.Events` turns them into messages for a process.

```elixir
{:ok, sub} = Lorax.Events.subscribe(doc)
```

Messages of a subscription carry `sub.id`, the integer id of the subscription:

  * `{:lorax_event, sub_id, %Lorax.Event{}}` for document and container subscriptions.
  * `{:lorax_local_update, sub_id, binary}` for local update streams.
  * `{:lorax_jsonpath, sub_id}` when a JSONPath subscription's results may have changed.
  * `{:lorax_ephemeral, sub_id, %{by, added, updated, removed}}` and
    `{:lorax_ephemeral_update, sub_id, binary}` for `Lorax.EphemeralStore`.

## Asynchronous delivery

User code never runs inside the NIF. Callbacks enqueue the event and a dispatcher thread sends
the message, so it arrives shortly after `Lorax.Doc.commit/2` returns. Messages of one document
are ordered. Always `receive` rather than assuming the message is already in the mailbox.

## The event struct

```elixir
%Lorax.Event{
  by: :local | :import | :checkout,
  origin: String.t() | nil,
  current_target: String.t() | nil,
  events: [%{target: String.t(), path: [term()], diff: diff}]
}
```

`origin` is the string given to `Lorax.Doc.commit/2` or `Lorax.Doc.import/3`. `diff` is one of:

  * `{:text, delta}` with Quill-style `%{insert: s}`, `%{retain: n}` and `%{delete: n}` items.
  * `{:list, delta}` with `%{insert: [value]}`, `%{retain: n}` and `%{delete: n}` items.
  * `{:map, %{key => value | :deleted}}`.
  * `{:tree, [%{action: :create | :move | :delete, target: id, parent: id | nil, index: n}]}`,
    where `parent: nil` is the root level and ids are `{peer, counter}`.
  * `{:counter, float}`.

## Subscribing to part of a document

```elixir
{:ok, sub} = Lorax.Events.subscribe(text)
{:ok, sub} = Lorax.Events.subscribe(doc, "cid:root-body:Text", self())
```

A container subscription reports changes to that container and its descendants.

## Lifetime

As with `Phoenix.PubSub`, a subscription is tied to the process that receives its messages.
It stays active until `Lorax.Events.unsubscribe/1` is called or that process exits; the native
side monitors the process and detaches the subscription when it goes down. The returned
`Lorax.Subscription` is only a handle, so discarding it (`{:ok, _} = Lorax.Events.subscribe(doc)`)
does not cancel anything. Subscribing on behalf of another pid ties the lifetime to that pid,
and subscribing an already dead pid returns an `:invalid_argument` error.

`unsubscribe/1` is idempotent, messages already queued may still arrive afterwards, and
`Lorax.Events.alive?/1` tells whether a subscription is still active.
