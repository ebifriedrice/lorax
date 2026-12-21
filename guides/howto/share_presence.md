# How to share presence

Cursors, selections and "who is online" do not belong in a document's history. Keep them in
a `Lorax.EphemeralStore`, a last-write-wins key-value store whose entries expire after a
timeout.

```elixir
alice = Lorax.EphemeralStore.new(30_000)
bob = Lorax.EphemeralStore.new(30_000)
```

## Set and read state

Keys are strings and values are any term that a map value could be:

```elixir
:ok = Lorax.EphemeralStore.set(alice, "alice", %{"cursor" => 3, "name" => "Alice"})
Lorax.EphemeralStore.get(alice, "alice")
#=> %{"cursor" => 3, "name" => "Alice"}
Lorax.EphemeralStore.keys(alice)
#=> ["alice"]
```

## Send the state to another store

Encode one key, or the whole store, and apply it on the other side:

```elixir
:ok = Lorax.EphemeralStore.apply(bob, Lorax.EphemeralStore.encode(alice, "alice"))
Lorax.EphemeralStore.get(bob, "alice")
#=> %{"cursor" => 3, "name" => "Alice"}

:ok = Lorax.EphemeralStore.apply(bob, Lorax.EphemeralStore.encode_all(alice))
```

`encode_all/1` is the right payload for a peer that has just joined.

## Broadcast changes as they happen

Subscribe to the store's local updates and forward each binary to the other peers. Entries
are ordered by a clock with millisecond resolution, so a second write to the same key has to
come at least a millisecond after the first to win; real presence traffic satisfies that
without effort, and the example waits a moment:

```elixir
{:ok, sub} = Lorax.EphemeralStore.subscribe_local_update(alice)
Process.sleep(5)
:ok = Lorax.EphemeralStore.set(alice, "alice", %{"cursor" => 7, "name" => "Alice"})

payload =
  receive do
    {:lorax_ephemeral_update, id, binary} when id == sub.id -> binary
  after
    1000 -> raise "no update"
  end

:ok = Lorax.EphemeralStore.apply(bob, payload)
Lorax.EphemeralStore.get(bob, "alice")
#=> %{"cursor" => 7, "name" => "Alice"}
```

## React to presence changes

`Lorax.EphemeralStore.subscribe/2` reports which keys were added, updated or removed, and
whether the cause was a local call, an applied payload or a timeout:

```elixir
{:ok, watch} = Lorax.EphemeralStore.subscribe(bob)
Process.sleep(5)
:ok = Lorax.EphemeralStore.set(alice, "alice", %{"cursor" => 9, "name" => "Alice"})
:ok = Lorax.EphemeralStore.apply(bob, Lorax.EphemeralStore.encode(alice, "alice"))

receive do
  {:lorax_ephemeral, id, %{by: by, updated: updated}} when id == watch.id -> {by, updated}
after
  1000 -> :timeout
end
#=> {:import, ["alice"]}
```

## Remove a participant

Delete a key when somebody leaves. Entries of peers that stop sending expire on their own
after the timeout, and `Lorax.EphemeralStore.remove_outdated/1` clears them eagerly:

```elixir
:ok = Lorax.EphemeralStore.delete(alice, "alice")
Lorax.EphemeralStore.keys(alice)
#=> []
:ok = Lorax.EphemeralStore.remove_outdated(bob)
```

> #### Lifetime {: .info}
>
> Subscriptions follow the same rules as document subscriptions: they last until
> `Lorax.Events.unsubscribe/1` or until the receiving process exits.

To have a process hold the store, expire entries, tie them to the processes that own them and
sync them across nodes, use `Lorax.Presence`, described in
[How to build presence with Lorax.Presence](build_presence_with_lorax_presence.md).
