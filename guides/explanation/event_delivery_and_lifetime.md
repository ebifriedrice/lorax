# Event delivery and subscription lifetime

Lorax reports changes to Elixir processes as messages. Two properties of that design surprise
people the first time: events arrive a moment after the call that caused them, and a
subscription belongs to a process, not to the value you got back. This page explains why both
are true.

## Why events are asynchronous

Loro calls a subscriber back synchronously, inside the operation that triggered the event: a
`commit`, an `import` or a `checkout` runs your callback before it returns. In the BEAM that
shape is awkward. The callback would execute in the middle of a NIF, where there is no
process to run Elixir code in, and where blocking or taking locks could stall a scheduler or
deadlock with the document that is currently being modified.

Lorax therefore does as little as possible in the callback. It turns the event into an owned
Rust value, puts it on a queue and returns. A single **dispatcher thread** takes events off
the queue, encodes them as Erlang terms and sends them to the subscribing processes. No user
code runs inside the NIF, and the callback takes no lock that the committing call could hold,
so the two cannot deadlock.

The consequence is that the message arrives *shortly after* `Lorax.Doc.commit/2` returns, not
before. Code that commits and then immediately looks in its mailbox may find it empty. Always
use `receive` with a timeout, as the tutorials and how-to guides do.

```elixir
doc = Lorax.new_doc(peer_id: 1)
{:ok, map} = Lorax.Doc.get_map(doc, "m")
{:ok, sub} = Lorax.Events.subscribe(doc)

:ok = Lorax.Map.put(map, "k", "v")
:ok = Lorax.Doc.commit(doc)

receive do
  {:lorax_event, id, %Lorax.Event{by: by}} when id == sub.id -> by
after
  1000 -> :timeout
end
#=> :local
```

## Ordering

Because there is one queue and one dispatcher, events are sent in the order they were queued,
and the queue order is the order of commits, imports and checkouts of a document. Messages
for one document therefore arrive in order. Across documents no order is promised, and
between an event and any other message sent by your own code there is no ordering either, as
usual for Erlang messages from different senders.

A single dispatcher is a deliberate trade. It keeps ordering trivial and reasoning simple, and
the work it does per event is small and non-blocking, namely encoding and `enif_send`.
Heavy lifting stays in your subscribers, which are normal processes.

## Why a subscription is bound to a process

The first design that comes to mind ties a subscription to the value returned by `subscribe`,
the way a file handle is closed when it is garbage collected. Lorax does not do that. With
garbage-collection-based cancellation, the line

```text
{:ok, _} = Lorax.Events.subscribe(doc)
```

would work in a test and then fail in production at some unpredictable moment, when the
discarded struct happened to be collected. A subscription whose lifetime depends on when the
collector runs is a trap.

Instead Lorax follows `Phoenix.PubSub` and the rest of the BEAM: the lifetime is that of the
**receiving process**. The native side monitors the pid you subscribed, and when the process
exits it detaches the subscription. The `Lorax.Subscription` struct is only a handle for
`Lorax.Events.unsubscribe/1` and `Lorax.Events.alive?/1` and carries the id that tags the
messages. Dropping it does nothing, and holding it does not keep anything alive.

This choice has direct consequences:

Subscribing on behalf of another pid ties the lifetime to that pid, which is what you want when
a supervisor-owned process sets up subscriptions for a worker. Subscribing a pid that is
already dead is a bug in the caller, and returns
`{:error, %Lorax.Error{kind: :invalid_argument}}` instead of leaking a subscription nobody
could receive from. `Lorax.Events.unsubscribe/1` is idempotent and may be called after the
receiver exits. Messages queued before an unsubscription can still be delivered afterwards,
because the dispatcher may already have them in hand.

> #### Choose the receiver deliberately {: .info}
>
> A subscription made in a short-lived process disappears with that process. Subscribe from
> the long-lived process that will handle the messages, or pass its pid explicitly.

## What the monitor costs

The monitor is an Erlang process monitor created through the NIF API, so a subscription is no
heavier than a monitor and a small native record. When many subscriptions point at the same
process, each has its own monitor, and all of them are released when the process dies.

## Kinds of messages

The same machinery carries every kind of message: document and container events, local
update payloads, JSONPath hints and the two kinds of ephemeral-store messages. They differ
only in what the callback queues. The tables of message formats are in the reference of
`Lorax.Events`.
