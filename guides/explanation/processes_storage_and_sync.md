# Processes, storage and sync

`Lorax.Doc` is a handle to native memory: it can be used from any process, and it does nothing
by itself. Everything an application needs around it, which is deciding who may touch it,
keeping it on disk and keeping copies in step, is left to the caller. The OTP layer
(`Lorax.Document`, `Lorax.Storage`, `Lorax.Presence`) is one answer to that. This page explains
the choices it makes and the trade-offs behind them. For how to use it, see
[How to run Lorax in your supervision tree](../howto/run_lorax_in_your_supervision_tree.md).

## One process per document

A document is owned by one process. All edits, reads, imports and exports go through it, and
the BEAM serializes them for free. This removes the questions that a shared handle raises: two
callers committing at once interleave their staged operations into one change, an import runs
while someone is half-way through a transaction, a snapshot is taken between two related edits.
With a process the unit of work is a function, `Lorax.Document.edit/3`, which runs to
completion, is committed and is stored before the next one starts.

The process is also the natural home for everything that has to happen *because* of a change:
appending it to the storage, sending it to the other copies, telling subscribers. Doing these in
one place, in one order, is what makes them exactly-once. The alternative, a subscription to the
document's local updates, delivers the same updates asynchronously, so a caller could not know
when its edit is stored. `edit/3` instead reads the version vector before and after the function
and exports exactly the operations in between, so the update is in hand when the call returns.

A process per document costs memory only while the document is open. Documents are started on
demand, and a document that nobody is using, that is, with no calls and no subscribers for
`:idle_timeout`, compacts and stops. It is the same idea as a connection pool that grows and
shrinks, with the storage as the source of truth. Hibernation shrinks the heap of a quiet
document in the meantime.

Documents are `:transient`: a crash is followed by a restart and a reload from the storage, a
normal stop is not. A crash costs the subscribers, who have to subscribe again, so the failures
that a caller can cause are kept away from it. If an edit function raises, throws or exits, the
operations it staged cannot be taken back one by one, but the storage holds the last state that
was acknowledged. The process therefore rebuilds the document from it, with the same peer id,
and keeps its pid, subscribers and place in the cluster. Nothing about the failed edit reaches
the storage, the subscribers or the other copies, and the failure is raised again in the caller
with its original stacktrace, the way `Agent.get/3` does it. The rebuild costs a load, which
is the price of a failed edit and nothing else, and an undo history starts again from empty.
A failing `read/3` needs no rollback, only a caller that receives the error. What still crashes
the process is a storage that cannot take an update, since the document could no longer promise
what it acknowledges.

## Append, then compact

Loro can export a document as a snapshot, which holds the whole state and history, or as updates,
which hold only some operations and are small. A storage that only ever kept snapshots would
rewrite the whole document on every edit, and one that only kept updates would grow forever and
load slower each time.

Lorax uses both, as databases do with a write-ahead log. Every change, local or imported, is
appended to the log of the document as an update, immediately, and is therefore durable as soon
as the call returns. Appending is cheap for the shipped adapters: an ETS insert, a file append, a
sequential write in RocksDB. After `:compact_every` appends, when the document stops and when
you call `Lorax.Document.compact/1`, the document exports a snapshot and asks the storage to
replace the log with it. Loading a document imports the snapshot and then replays the
remaining updates.

Because the update is stored when the edit returns, there is no timer, no dirty flag and no
window in which an acknowledged edit exists only in memory. The cost is one storage call per
change; if that is too much for a very chatty document, raise the work done per change, for
instance by batching several operations in one `edit/3` call, which is one commit and one
append.

## Why sequence numbers make compaction safe

Compaction must not lose an update that is appended while it runs. A snapshot is exported at one
moment, and by the time the storage has written it, the log may have grown. If compaction meant
"delete all updates", the late ones would vanish.

The storage therefore numbers the updates of each document, 1, 2, 3 and so on, and
`append_update/4` returns the number. A compaction says which number its snapshot covers, and
the storage deletes the updates up to that number and no further. Anything appended later has
a higher number and stays. The document knows what its snapshot covers because it is the only
writer and the snapshot was exported after its last append.

```text
log:       1  2  3  4  5  6          snapshot S covers up to 4
compact:   S  .  .  .  5  6          5 and 6 stay, even if they were written during the compaction
```

The rest follows from Loro. Importing an update twice is harmless and updates commute, so the
storage only has to guarantee that a reader never sees an old snapshot together with a log that
already lost updates. A snapshot together with updates it already includes is fine. The memory
adapter relies on this by reading the log before the snapshot; the file adapter writes the new
snapshot before it rewrites the log, so a crash between the two leaves both; RocksDB does the
whole thing in one write batch.

## Syncing copies with :pg

Documents with the same id on different nodes, or in different instances that share a scope,
join the process group `{:lorax_doc, id}` of a `:pg` scope. The group is how they find each other
without a registry of their own: `:pg` is part of OTP, spans connected nodes and cleans up when
a process dies. Lorax adds no dependency on Phoenix or on a message broker.

Sync is a small protocol of plain messages:

  * `{:lorax_sync, :update, id, binary}` carries an update. A document broadcasts one to its peers
    after every local change or `apply_update/3`.
  * `{:lorax_sync, :vv, id, from, version_vector}` announces what a document has. The receiver
    compares it with its own. If it has operations the sender lacks, it replies with an
    `:update` containing exactly those. If the sender has operations it lacks, it announces its
    own version back, so the sender replies in turn. Equal versions end the exchange.

A document announces its version when it starts, when `:pg` reports that a peer joined and every
`:sync_interval`. That covers a late joiner, nodes that reconnect after a partition (`:pg`
merges groups on reconnection and reports the new members) and any message lost on the way.
This periodic exchange of summaries, to find and repair what differs, is called anti-entropy. It
is the safety net, so the broadcast of each update does not have to be reliable.

An update that came from a peer is stored and shown to subscribers, but never broadcast again.
Without that rule, each of N copies would forward each update to the other N-1, forever. Updates
that arrive with missing dependencies are kept by Loro as pending, and trigger an immediate
announcement to ask for the rest.

Each copy has its own storage, and each stores the updates it receives. Nothing is shared and
nothing needs a leader: any copy can accept edits at any time, including while partitioned, and
the CRDT merges them when the copies meet. The price is that every copy holds the whole
document.

## Presence is a different kind of state

`Lorax.Presence` follows the same scheme with less to remember. Its state lives in a
`Lorax.EphemeralStore`, last-write-wins by key with a timeout, so it has no history to
persist, nothing to compact and nothing to repair beyond sending the whole current state to a
newcomer. Entries that nobody refreshes expire on every node on their own, which is how the
state of a crashed node disappears, and entries tied to an owner process disappear when it does.

## Durability trade-offs

The durability setting says what "stored" means when a call returns.

| Setting     | Memory | File                      | RocksDB                    | Survives                     |
| ----------- | ------ | ------------------------- | -------------------------- | ---------------------------- |
| `:buffered` | ETS    | `write`, no `fsync`       | WAL write, no sync         | VM crash, not power loss     |
| `:sync`     | ETS    | `fsync` file and directory| WAL write with sync        | power loss                   |

`:sync` costs a flush per change, which is milliseconds on a spinning disk and well under one
on an NVMe drive, so use it where an edit must not be lost and leave the rest buffered.
Compactions use the same setting. In every case a crash of the VM loses nothing that was
acknowledged, because the operating system owns the written data from the moment `write`
returns.

## The RocksDB key layout

The RocksDB adapter keeps two column families. `snapshots` maps a document id to the covered
sequence number and the snapshot. `updates` maps a key built from the id length, the id and the
sequence number, all big-endian, to the update:

```text
<<byte_size(id)::16, id::binary, seq::64>>
```

Keys sort by id length first, then id, then sequence number, so the updates of a document are
contiguous and in order. Loading is one range scan, bounded by `iterate_upper_bound`, over a
single prefix. Compaction puts the snapshot and range-deletes the keys from sequence 0 up to
the covered number in one atomic write batch. A range delete is a single tombstone however
many updates it removes, which suits a workload that writes many small updates and drops them in
bulk. The next sequence number of each document is held in an ETS counter that is filled when a
document is loaded, so an append does not read the database.

The file adapter has the same shape in files: a snapshot, written aside and renamed, and a log of
frames with a length, a checksum and a sequence number, whose torn tail is dropped on load.

## What is not here

Nothing in this layer decides who may read or write a document, how clients connect or how
documents are sharded across nodes. It does not guarantee that every node holds every document;
it syncs the ones that are open. A document opened only on node A is read from A's storage.
Those belong to the application, and the process layer gives them clear places to attach to:
`Lorax.open/3` for access, `Lorax.Document.apply_update/3` for what clients send, subscriptions
for what they receive, and the storage behaviour for where it all lives.
