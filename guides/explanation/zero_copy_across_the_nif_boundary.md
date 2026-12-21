# Zero copy across the NIF boundary

Lorax moves potentially large binaries (snapshots, updates, long texts) between the BEAM and
Rust. Copying them at each crossing would cost time and memory, so Lorax avoids it where it
can. This page explains how, what the rules are, and where the technique stops helping. The
rules themselves are summarised in the reference of `Lorax.Doc` and `Lorax.Text`.

## Inputs are borrowed

A binary you pass in, for example the argument of `Lorax.Doc.import/3` or the string given to
`Lorax.Text.insert/3`, lives on the BEAM heap or in its reference-counted binary space. The
native code gets a slice that points at that memory and reads it in place while the call is
running. Nothing is copied before Loro parses the bytes, and a sub-binary made with
`binary_part/3` works exactly like a whole binary, because it is just a view.

This is safe because a NIF call cannot overlap with garbage collection of its own arguments:
the arguments stay alive for the duration of the call, and the slice is not kept afterwards.
Whatever Loro needs to retain, such as the text you inserted, it copies into its own storage
as part of the operation, which is the unavoidable cost of storing it.

There is one exception. `Lorax.Doc.import_batch/2` hands a list of blobs to Loro in one call,
and Loro takes owned buffers for them, so each blob is copied once before the import.

## Outputs of 64 bytes or more point at Rust memory

For results the situation is reversed: the native side owns the bytes. Loro has produced an
export or already holds a string, and copying it into a fresh BEAM binary would double its
footprint. Instead Lorax moves the buffer into a **resource** and gives the BEAM a *resource
binary*, an ordinary-looking binary whose bytes live inside the resource. The BEAM garbage
collector keeps the resource alive while any binary refers to it and releases the Rust memory
when the last reference is gone.

Short outputs do not follow this path. Below 64 bytes a heap binary is cheaper than a
resource, so the bytes are copied. The threshold applies to exports, snapshots,
`Lorax.Text.to_string/1`, large string and binary values read from containers, update
payloads sent to subscribers, and encoded ephemeral state.

## What it means for your code

A resource binary is a normal binary. You can match on it, send it to other processes on the
same node, write it to a file or pass it to `:erlang.byte_size/1`. Two things behave
differently from what you may expect.

First, `:binary.referenced_byte_size/1` does not report the payload size. The binary refers to
memory outside the BEAM heap, so the number is small and has nothing to do with the buffer.
Use `byte_size/1` for the length; use `:erlang.memory(:binary)` only knowing that resources
are accounted through the garbage collector's view and not as binary memory.

```elixir
doc = Lorax.new_doc(peer_id: 1)
{:ok, text} = Lorax.Doc.get_text(doc, "t")
:ok = Lorax.Text.insert(text, 0, String.duplicate("a", 10_000))
:ok = Lorax.Doc.commit(doc)

snapshot = Lorax.Doc.export!(doc)
byte_size(snapshot) >= 64
#=> true
:binary.referenced_byte_size(snapshot) < byte_size(snapshot)
#=> true
```

Second, the memory is held for as long as the binary is reachable. A long-lived process that
keeps a resource binary in its state keeps the Rust buffer too, even if it is the only one
that uses it. Hold on to large exports only as long as you need them, or copy them with
`:binary.copy/1` into an ordinary binary if you want to release the resource and keep the
bytes.

Sending a resource binary to another node serialises it like any binary, so distribution
copies it, as it would any other large term.

## Where zero copy stops

Zero copy covers raw bytes and strings. Structured values, such as the result of
`Lorax.Doc.get_deep_value/1`, a delta or an event, are built term by term on the BEAM heap,
because there is no way to point a map or a list at foreign memory. Their leaves that are
large strings or binaries are resource binaries, so the bulk of the data is still shared,
while the skeleton is allocated afresh.

Inputs that Loro stores, such as inserted text and map values, end up copied into the
document. Zero copy is about not copying *in addition* to that, in the I/O of the NIF.

## Why a threshold of 64 bytes

Creating a resource costs an allocation, a registration with the VM and later a destructor
call. For small buffers that is more expensive than copying, and small binaries benefit from
being heap binaries, which the garbage collector can free along with the process. The value
is the same as the BEAM's own cut-off between heap binaries and reference-counted ones, which
keeps the behaviour predictable: from 64 bytes upward, a binary is something you share, not
copy.
