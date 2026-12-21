# CRDTs and the Loro model in Lorax

Lorax exposes a Loro document to Elixir. Using it well is easier once you have a picture of
what a document is, where versions come from and what "commit" and "detached" really mean.
This page builds that picture.

## Replicas that merge without coordination

A conflict-free replicated data type (CRDT) is a data structure designed so that independent
copies can be edited at the same time, without locks or a central server, and still agree
afterwards. The requirement is that applying the same set of changes gives the same state,
whatever order they arrive in. A replica that has seen the same changes as another replica
is guaranteed to look identical to it.

That guarantee is what makes the sync code in Lorax small. There is no conflict callback, no
"theirs or mine" choice: you move changes from one place to another, and the data structure
merges them. What you decide is which changes to move and when.

## Peers, operations and changes

Every replica of a document has a **peer id**, a 64-bit integer. Each edit it makes is an
**operation**, identified by the pair of its peer id and a counter that grows with every
operation of that peer. In the notation of Loro, `1@7` is the operation with counter 7 from
peer 1; Lorax writes it as the tuple `{1, 7}`.

Two peers must not share a peer id. If they did, their operations would claim the same
identities for different edits. Loro picks a random id by default, which makes a collision
negligible, and `Lorax.Doc.new/1` lets you choose your own when you need stable ids, for
example in tests.

Operations are grouped into **changes**. A change is a run of consecutive operations from one
peer, carrying a message, a timestamp and the identifiers of the changes it was made on top
of. The history of a document is a directed graph of changes, not a straight line, because
concurrent edits fork it and merging joins it again.

## Versions: version vectors and frontiers

A **version** is a point in that graph, and Loro offers two ways to name one.

A *version vector* maps every peer to how many of its operations are included:
`%{1 => 3, 2 => 5}` means the first three operations of peer 1 and the first five of peer 2.
The counter is exclusive, an upper bound. Version vectors are what peers exchange to learn
what the other side lacks, which is why `Lorax.Doc.export/2` accepts one in `{:updates, vv}`.

*Frontiers* name a version by the latest operations only: a list of `{peer, counter}` ids
such as `[{1, 2}, {2, 4}]`, one for each concurrent tip, with the counter being the id of the
last operation itself (inclusive). Frontiers are tiny and are what you use to check out, fork
or diff at a version, because a version is fully determined by its tips and their causes.

The two views convert into each other with `Lorax.Doc.frontiers_to_vv/2` and
`Lorax.Doc.vv_to_frontiers/2`. When you compare two version vectors the answer can be
`:lt`, `:eq`, `:gt` or `:concurrent`. The last one is the interesting one: neither side
includes the other, so each has something to give.

```elixir
Lorax.VersionVector.compare(%{1 => 3}, %{2 => 1})
#=> :concurrent
```

A document has two versions at any time: the one of its **operation log** (`oplog`), which is
everything it has received, and the one of its **state**, which is what the containers show.
They are the same, except while the document is detached.

## Containers

The content of a document is a set of named **root containers**, each of one kind: a map, a
list, a movable list, a text, a tree or a counter. Containers can hold other containers, so a
document is a tree of them. Each container has an id, a string such as `cid:root-body:Text`
for a root container, and `Lorax.Map`, `Lorax.Text` and the others are handles to the
container with that id.

Each kind merges concurrent edits in its own way. A map keeps the last write per key; a
list orders concurrent inserts deterministically; a movable list adds moves that keep an
element's identity; a text merges inserts and deletes and carries marks; a tree allows moving
subtrees and resolves moves that would form a cycle; a counter sums increments. Containers are
created lazily by name, so two peers that each ask for `"root"` get the same container.

## Commits and pending operations

Calling `Lorax.Map.put/3` does not immediately publish a change. Edits are recorded as
pending operations in an implicit transaction, and `Lorax.Doc.commit/2` closes the
transaction and turns them into a change. Everything that publishes work to other parties
happens at commit: events fire, local updates are produced, and exports include the change.
Several edits in one transaction become one change, which is the unit of undo, of metadata
(the commit message) and of event delivery.

Commit also records a message, which is stored in history, and an origin, which is not stored
and only labels the events of that commit for subscribers. Exports and imports implicitly
commit pending operations first, so that nothing you wrote is left out.

## Detached state

`Lorax.Doc.checkout/2` moves the state to an old version while the operation log keeps
everything. The document is then **detached**: its state and its latest version differ, and
edits are refused, because they would have to be built on top of a past version. Returning to
the latest version, with `Lorax.Doc.checkout_to_latest/1` or `Lorax.Doc.attach/1`, makes the
document editable again. `Lorax.Doc.fork_at/2` is the way to get an editable document at a
past version, and `Lorax.Doc.revert_to/2` is the way to make the *present* look like the past
by adding new operations on top, which keeps the history intact and shareable.

## Compacting history

History grows with every edit. Shallow snapshots cut it: the state is kept in full, but the
history before a chosen version is discarded. A document restored from a shallow snapshot
knows only what happened since, so it cannot check out or diff before that version. This is
the usual trade between auditability and storage, and it is why `Lorax.Doc.shallow?/1` exists.

Ephemeral state such as cursors and presence deliberately stays outside the document, in a
`Lorax.EphemeralStore`, because it is useful only while it is fresh and would otherwise be
kept in history forever.
