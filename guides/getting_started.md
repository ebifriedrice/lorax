# Getting started

Lorax wraps [Loro](https://loro.dev) documents. A `Lorax.Doc` is the root of a tree of
containers; you obtain containers by name from the document and edit them. Edits are grouped
into changes by `Lorax.Doc.commit/2`.

## Documents and containers

```elixir
doc = Lorax.new_doc()

{:ok, map} = Lorax.Doc.get_map(doc, "root")
{:ok, list} = Lorax.Doc.get_list(doc, "items")
{:ok, text} = Lorax.Doc.get_text(doc, "body")
```

The other root containers are `Lorax.MovableList`, `Lorax.Tree` and `Lorax.Counter`
(`get_movable_list/2`, `get_tree/2`, `get_counter/2`). Containers can also be nested:
`Lorax.Map.put_container/3` and `Lorax.List.insert_container/3` create a child container of a
given kind and return it.

```elixir
:ok = Lorax.Map.put(map, "title", "Hello")
:ok = Lorax.List.push(list, 1)
:ok = Lorax.Text.insert(text, 0, "Hello")
:ok = Lorax.Doc.commit(doc)

Lorax.Doc.get_deep_value(doc)
#=> %{"body" => "Hello", "items" => [1], "root" => %{"title" => "Hello"}}
```

## Values

Maps and lists accept `nil`, booleans, integers, floats, strings, lists and string-keyed
maps. Raw bytes are written as `{:binary, bin}` so that they stay distinct from strings.

## Errors

Fallible functions return `{:ok, value}` or `{:error, %Lorax.Error{kind: kind, message: msg}}`.
The `!` variants raise `Lorax.Error`.

## Commit metadata

`Lorax.Doc.commit/2` accepts `message:` (stored in history), `origin:` (reported to
subscribers, not stored) and `timestamp:`.

## History

`Lorax.Doc.checkout/2` moves the document to a past version given as frontiers
(`[{peer, counter}]`), which detaches it; `Lorax.Doc.checkout_to_latest/1` returns to the
present. `Lorax.Doc.fork/1` and `Lorax.Doc.fork_at/2` create independent copies. Use
`Lorax.Doc.diff/3` and `Lorax.Doc.revert_to/2` to inspect and undo ranges of history, and
`Lorax.UndoManager` for interactive undo and redo.

## Next steps

See [Sync](sync.md) to replicate documents, [Events](events.md) to react to changes and
[Zero copy](zero_copy.md) for the performance model.
