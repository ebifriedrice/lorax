# Scheduling and concurrency

A NIF runs on a BEAM scheduler thread and the scheduler cannot do anything else until it
returns. This page explains how Lorax keeps long native calls from hurting the rest of your
system, and what you can and cannot do with a document from several processes.

## Normal and dirty schedulers

The BEAM expects a NIF to finish within about a millisecond. A call that takes longer holds
its scheduler, delays the Erlang processes queued behind it and, if enough of them do it at
once, affects latency across the whole node. For long calls the VM has **dirty schedulers**,
separate threads on which a NIF may run as long as it needs.

Lorax assigns each function by how much work it can do. Reads and small edits, such as
getting a value or inserting a few characters, run on normal schedulers, where they cost no
more than a function call. Operations whose cost grows with the size of the document or its
history run on the dirty CPU schedulers: import and export, snapshot loading, checkout, fork,
diff, apply_diff and revert, JSONPath queries, JSON updates, building the deep value of a large
document, `Lorax.Text.update/2` and `Lorax.Text.update_by_line/2`, and undo and redo. A few
of them move to the dirty IO schedulers when the document spills to disk, as described below.

From Elixir there is nothing to choose; the scheduling is part of the function. What you see
is that an `export!/2` of a large document takes a while but does not stall unrelated processes.

## Documents that spill to disk

A document with a `:spill_dir` in its memory budget, see
[How to bound memory and spill to disk](../howto/bound_memory_and_spill_to_disk.md), stops being
purely CPU work. After a commit, import, checkout and similar operations Loro compacts what is
over the budget and writes it to a file, and later calls read those files back with ordinary
blocking file reads. A thread that waits on a disk is the textbook job of a **dirty IO
scheduler**; leaving it on a dirty CPU scheduler would let a slow disk eat the threads that your
CPU-bound work, and everybody else's, depends on, and on a normal scheduler it would stall
unrelated processes.

Registering every such function on the IO schedulers would be wrong in the other direction. The
pool of dirty IO schedulers is small (ten threads by default) and shared with the file and
socket work of your whole node, and an in-memory document never touches the disk. So Lorax
decides per call. A function that can do file IO starts where its cost belongs for an
in-memory document, normal or dirty CPU, and if the document has a spill directory it
reschedules itself onto a dirty IO scheduler before doing any work. The VM supports exactly this
(`enif_schedule_nif`), it costs one extra scheduling hop, and it is invisible to the caller.

The functions that do this are `Lorax.Doc.commit/2`, `import/3`, `import_batch/2`, `export/2`,
`checkout/2`, `checkout_to_latest/1`, `attach/1`, `fork/2`, `fork_at/3`, `revert_to/2`,
`diff/3`, `apply_diff/2`, `jsonpath/2`, `export_json_updates/3`, `import_json_updates/2`,
`compact_change_store/1`, `get_deep_value/1`, `get_change/2`, `reclaim_memory/1` and
`reclaim_to_budget/1`. `set_memory_budget/2`, which creates files and moves tables, and a
`from_snapshot/2` with a budget always run on a dirty IO scheduler. You can see the effect by
watching `:erlang.statistics(:microstate_accounting)`: a spilling document's commits and exports
show up under the dirty IO schedulers, an in-memory document's under the dirty CPU schedulers.

### What stays where it is

Two groups of calls are not rescheduled, and it is worth knowing which.

Reading or editing a container, such as `Lorax.Map.get/2` or `Lorax.Text.to_string/1`, does not
go through the document handle, so Lorax cannot tell from the call whether the document spills.
When Loro has demoted a container's state to make room, the next read of that container loads
it back from the spill file, which is one blocking read of a compressed block. Loro favours
recently used containers, so the ones you work with stay resident; the demoted ones are read
rarely and the read is usually answered from the operating system's page cache, which makes it a
matter of microseconds. It is not free on a slow or remote disk. Keep the spill directory on a
local disk, and if a workload reads many cold containers in a row, fetch them through a function
that is rescheduled, such as `Lorax.Doc.get_deep_value/1`, or do the reading in a process of its own.

`Lorax.UndoManager` calls, such as `undo/1`, hold no reference to the document either and run on
the dirty CPU schedulers as before. An undo step reads the history it reverts, so it can touch
a spill file as well, with the same remedy.

## Spill files live as long as the document

A spill file is private to the document that wrote it. It is created with the name
`loro-kv-<os pid>-<n>.sst` and mode `0600`, never reopened by anything, and deleted when the
document's native memory is freed. That moment is not under your control and not tied to
`commit`: it is when the BEAM garbage-collects the last handle to the document, as for any
[shared reference](#handles-are-shared-references), so a handle kept in a process's state keeps
its files, and a document that nobody refers to any longer loses them promptly after the next
garbage collection of the holder.

Two consequences follow. A spill file is not persistence: it cannot be reopened after a restart,
and it is incomplete without the document's memory, so keep writing
[snapshots](../howto/persist_and_restore.md) for anything that must survive. And if the VM dies
without freeing its documents, such as after `kill -9` or an out-of-memory kill, their files stay
where they are. Lorax removes the files of dead processes from the configured spill directory
when the application starts, and `Lorax.Spill.clean_orphans/1` does it for any other directory;
files of a process that is still running are never touched, so several nodes can share one
directory. Size the disk for the worst case in which orphans pile up between restarts.

## Handles are shared references

A `Lorax.Doc` or `Lorax.Map` is a small struct around a reference to a native resource. It can
be sent to other processes on the same node like any term, and all holders point at the very
same document. Editing through one handle is visible through all of them.

When the last reference to the resource disappears, the garbage collector frees the document.
There is no `close` function, and none is needed. A reference that is held in a process's state
or in a message keeps the document alive.

Handles are meaningful only on the node that created them. Sending one to another node gives a
reference that cannot be used there; to share a document across nodes, send its updates, as the
[sync guide](../howto/sync_two_peers.md) shows.

## Thread safety

The native document is internally synchronised, so calling functions on the same document from
several processes at once is safe: calls are serialised by Loro, not interleaved halfway through
an operation. This protects memory safety and the invariants of the data structure, but not
the *meaning* of your program. If two processes each read a value, compute and write it back,
one can overwrite the other. The CRDT merges the writes as it would from two peers, and which one
wins follows the merge rules of the container.

Pending operations belong to the document and not to a process. If two processes edit the same
document and one calls `Lorax.Doc.commit/2`, the commit includes the other's staged edits too.
When different parties must have separate changes, give each its own document and merge them
by exchanging updates, which is what the CRDT is for.

A common and simple arrangement is one process per document that owns every edit, like the
`Peer` of [A shared document across processes](../tutorials/shared_document_across_processes.md).
That gives you a natural place for ordering, backpressure and the document's lifecycle, and
callers talk to it with ordinary messages.

## Interaction between events and schedulers

Subscriber callbacks run on whichever thread performs the commit, which may be a dirty
scheduler. They only enqueue an event, so they are short and safe there. Delivery to the
subscribing processes is done by the dispatcher thread, not by a scheduler, so a slow
subscriber cannot block a commit: its messages simply wait in its mailbox, as any process's
would. See [Event delivery and subscription lifetime](event_delivery_and_lifetime.md).
