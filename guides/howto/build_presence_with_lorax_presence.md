# How to build presence with Lorax.Presence

`Lorax.Presence` tracks who is online and what they are doing, per topic. It keeps entries in a
process that expires them, ties them to the processes that own them and syncs them across
nodes. For the low-level store behind it see [How to share presence](share_presence.md).

## Open a topic and subscribe

A topic is a string; the server is started on first use and found again by name. Start an
instance for the examples, open a topic and subscribe the shell. The server then sends
`{:lorax_presence, topic, change}` messages, with the keys that were added, updated and removed:

```elixir
{:ok, _} = Lorax.start_link(name: PresenceHowto, scope: :presence_howto)
{:ok, room} = Lorax.Presence.open(PresenceHowto, "room:lobby")
:ok = Lorax.Presence.subscribe(room)

:ok = Lorax.Presence.put(room, "user:bob", %{"name" => "Bob"})

receive do
  {:lorax_presence, "room:lobby", %{added: ["user:bob"]} = change} -> change
after
  1000 -> :timeout
end
#=> %{added: ["user:bob"], updated: [], removed: []}
```

Subscribers are monitored and dropped when they exit. The messages carry keys, not values, so
you read the current value with `get/2` or the whole picture with `list/1`. Keys are strings
and values are maps, lists, strings, numbers and booleans, anything that a Loro map value can
hold.

## Track a connection

The entries of a connected user should disappear when the user's process ends. Give `put/4`
the process as `:owner`; the server monitors it and deletes the entry on exit. While the owner
is alive the entry is also refreshed, so it never times out:

```elixir
user = spawn(fn -> receive do: (:stop -> :ok) end)

:ok = Lorax.Presence.put(room, "user:alice", %{"name" => "Alice", "cursor" => 0}, owner: user)
Lorax.Presence.get(room, "user:alice")
#=> %{"name" => "Alice", "cursor" => 0}
```

In a Phoenix channel or LiveView the owner is `self()` in `join/3` or `mount/3`.

## Update the entry

Call `put/4` again with the new value. Moving a cursor is a put per movement; it is cheap, and
only the entry travels to the other servers:

```elixir
:ok = Lorax.Presence.put(room, "user:alice", %{"name" => "Alice", "cursor" => 7}, owner: user)
Lorax.Presence.list(room)
#=> %{"user:alice" => %{"name" => "Alice", "cursor" => 7}, "user:bob" => %{"name" => "Bob"}}
```

## Let entries go away

When the owner exits the entry is removed and subscribers hear about it:

```elixir
send(user, :stop)

receive do
  {:lorax_presence, "room:lobby", %{removed: ["user:alice"] = removed}} -> removed
after
  1000 -> :timeout
end
#=> ["user:alice"]
```

An entry put without an owner, such as Bob's, has to be refreshed by whoever put it, or it
expires after the timeout. The timeout defaults to `:ephemeral_timeout`, 30 seconds, and can
be set per instance, per topic or in the configuration:

```elixir
{:ok, _short} =
  Lorax.Presence.open(PresenceHowto, "room:short", timeout: 5_000, sweep_interval: 1_000)
```

Expired entries are removed by a sweep every `:sweep_interval`, 5 seconds by default. Call
`Lorax.Presence.sweep/1` to remove them at once, which tests find handy.

## Across nodes

Servers of the same topic on instances that share a `:pg` scope exchange their entries. A new
server receives the current state when it opens, and entries of a node that disappears expire
on the others after the timeout. The scope is explained in
[How to sync documents across a cluster](sync_documents_across_a_cluster.md).

Presence is not persisted. It is rebuilt by the owners that re-put their entries after a
restart.
