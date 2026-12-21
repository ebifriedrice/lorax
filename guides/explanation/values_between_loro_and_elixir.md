# How values map between Loro and Elixir

Loro stores dynamically typed values in maps, lists, text attributes and ephemeral stores.
Lorax converts them to and from Elixir terms at the NIF boundary. This page explains the
mapping and the reasoning behind its less obvious parts. The shapes themselves are listed in
the `Lorax.Map` and `Lorax.Doc` reference.

## The mapping

| Loro value        | Elixir term                                |
| ----------------- | ------------------------------------------ |
| null              | `nil`                                      |
| bool              | `true` or `false`                          |
| i64               | integer                                    |
| double            | float                                      |
| string            | binary (UTF-8 string)                      |
| binary            | `{:binary, bytes}`                         |
| list              | list                                       |
| map               | map with string keys                       |
| container         | a container struct, such as `%Lorax.Map{}` |

Going the other way, Lorax accepts the same terms. Atoms other than `nil`, `true` and
`false`, tuples other than `{:binary, bytes}`, integers beyond 64 bits and nested map keys
that are neither strings nor atoms are rejected with an `:invalid_argument` error rather
than being silently converted, because the other peers, which may not be written in Elixir,
have no such concepts.

## Why binaries are tagged

An Elixir binary is both a string and a byte buffer, while Loro keeps strings and binaries
apart: they have different encodings and different behaviour in the UI of a CRDT-based
application. Lorax therefore reads a plain Elixir binary as a Loro *string*, and asks you to
wrap raw bytes explicitly as `{:binary, bytes}`. Reading back, you can tell the two apart:

```elixir
doc = Lorax.new_doc(peer_id: 1)
{:ok, map} = Lorax.Doc.get_map(doc, "m")
:ok = Lorax.Map.put(map, "text", "hello")
:ok = Lorax.Map.put(map, "bytes", {:binary, <<0, 1, 2>>})

Lorax.Map.get(map, "text")
#=> "hello"
Lorax.Map.get(map, "bytes")
#=> {:binary, <<0, 1, 2>>}
```

The alternative, guessing from whether the bytes are valid UTF-8, would make the same
Elixir term mean different things depending on its contents.

## Containers are references, not values

Reading a key that holds a nested container returns a container handle, not a copy of its
contents. The handle is live: editing through it edits the document, and reading it later
sees later edits. When you want plain data, use the `deep_value` functions, which resolve every
nested container, or `Lorax.Doc.get_deep_value/1` for the whole document. The shallow
variants such as `Lorax.Map.to_map/1` show nested containers as `{:container_id, id}` and are
cheaper when you do not need the content.

```elixir
child = Lorax.Map.put_container!(map, "child", :map)
:ok = Lorax.Map.put(child, "a", 1)

match?({:container_id, _id}, Lorax.Map.to_map(map)["child"])
#=> true
Lorax.Map.deep_value(map) |> Map.get("child")
#=> %{"a" => 1}
```

## Identifiers

Several identifiers appear as plain terms so that you can pattern match and compare them:

Operation ids and tree node ids are `{peer, counter}` tuples. Version vectors are maps from
peer id to counter. Frontiers are lists of `{peer, counter}`. Container ids are strings.
Text positions are integers, counted in Unicode code points unless the function name says
`_utf8` or `_utf16`, because those are the units editors and wire formats disagree about and
the choice has to be visible at the call site.

## Numbers

Integers must fit a signed 64-bit range, and floats are IEEE doubles. Counters are floats,
even when you increment them by integers, because Loro's counter container is defined on
doubles.
