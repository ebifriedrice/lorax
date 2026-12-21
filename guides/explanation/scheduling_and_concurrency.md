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
document, `Lorax.Text.update/2` and `Lorax.Text.update_by_line/2`, and undo and redo.

From Elixir there is nothing to choose; the scheduling is part of the function. What you see
is that an `export!/2` of a large document takes a while but does not stall unrelated processes.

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
