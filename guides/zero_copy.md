# Zero copy and scheduling

Lorax avoids copying large payloads between the BEAM and Rust where it can.

## Inputs

Binaries and strings you pass to Lorax (`Lorax.Doc.import/3`, `Lorax.Text.insert/3`,
`Lorax.Map.put/3`, ephemeral payloads) are decoded by borrowing the memory owned by the BEAM,
so nothing is copied before Loro parses them. A sub-binary created with `binary_part/3` works
exactly like a whole binary. `Lorax.Doc.import_batch/2` is the exception: Loro takes owned
buffers there, so each blob is copied once.

## Outputs

Outputs of 64 bytes or more are resource binaries: the BEAM holds a binary whose bytes point
into memory owned by Rust, which is released when the garbage collector drops the last
reference. This applies to exports and snapshots, `Lorax.Text.to_string/1`, large string and
binary values and local update payloads. Outputs under 64 bytes are copied into ordinary
binaries because that is cheaper than a resource.

```elixir
snapshot = Lorax.Doc.export!(doc)
byte_size(snapshot)
:binary.referenced_byte_size(snapshot)
#=> a small number: the buffer lives outside the BEAM heap
```

`:binary.referenced_byte_size/1` therefore does not report the buffer size, and the memory is
visible in `:erlang.memory(:binary)` only through the garbage collector's accounting of
resources. Dropping all references and running a collection frees the buffer.

Keep large binaries alive only as long as needed. A long-lived process that holds a resource
binary holds the Rust buffer too.

## Value representation

Raw bytes stored in a container are `{:binary, bin}`, to distinguish them from strings when
reading values back.

## Schedulers

Cheap operations (single inserts, reads) run on normal schedulers. Heavy operations such as
import, export, checkout, diff and snapshot loading run on dirty CPU schedulers, so they can
take milliseconds without stalling other Elixir processes.
