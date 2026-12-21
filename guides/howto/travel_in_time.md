# How to travel in time

A document keeps its history, so you can look at an earlier version, branch from it, or undo
a stretch of edits. Versions are named by frontiers, a list of `{peer, counter}` operation
ids.

```elixir
doc = Lorax.new_doc(peer_id: 1)
{:ok, text} = Lorax.Doc.get_text(doc, "t")

:ok = Lorax.Text.insert(text, 0, "one")
:ok = Lorax.Doc.commit(doc)
v1 = Lorax.Doc.oplog_frontiers(doc)

:ok = Lorax.Text.insert(text, 3, " two")
:ok = Lorax.Doc.commit(doc)
v2 = Lorax.Doc.oplog_frontiers(doc)
```

## Look at an old version

`Lorax.Doc.checkout/2` shows a past version and detaches the document, which refuses edits
until you return:

```elixir
:ok = Lorax.Doc.checkout(doc, v1)
Lorax.Text.to_string(text)
#=> "one"
Lorax.Doc.detached?(doc)
#=> true

:ok = Lorax.Doc.checkout_to_latest(doc)
Lorax.Text.to_string(text)
#=> "one two"
Lorax.Doc.detached?(doc)
#=> false
```

## Branch from an old version

`Lorax.Doc.fork_at/2` returns an independent document as it was at a version, which is free
to be edited. `Lorax.Doc.fork/1` copies the current version:

```elixir
{:ok, branch} = Lorax.Doc.fork_at(doc, v1)
{:ok, branch_text} = Lorax.Doc.get_text(branch, "t")
:ok = Lorax.Text.insert(branch_text, 3, " alternative")
:ok = Lorax.Doc.commit(branch)
Lorax.Text.to_string(branch_text)
#=> "one alternative"
Lorax.Text.to_string(text)
#=> "one two"
```

The branch has a fresh peer id, so merging it back into the original works like any other
sync:

```elixir
Lorax.Doc.import!(doc, Lorax.Doc.export!(branch, {:updates, Lorax.Doc.oplog_vv(doc)}))
String.length(Lorax.Text.to_string(text)) > 7
#=> true
```

## Undo a stretch of history

`Lorax.Doc.revert_to/2` produces new operations that bring the state back to a version.
History is kept: the revert is itself a change that others receive.

```elixir
:ok = Lorax.Doc.revert_to(doc, v1)
Lorax.Text.to_string(text)
#=> "one"
```

## Compute and replay a diff

`Lorax.Doc.diff/3` describes what changed between two versions, and `Lorax.Doc.apply_diff/2`
applies such a description to a document as new local operations. The diff has the shape of
`t:Lorax.Doc.diff/0`:

```elixir
{:ok, diff} = Lorax.Doc.diff(doc, v1, v2)

other = Lorax.new_doc(peer_id: 2)
{:ok, other_text} = Lorax.Doc.get_text(other, "t")
:ok = Lorax.Text.insert(other_text, 0, "one")
:ok = Lorax.Doc.commit(other)

:ok = Lorax.Doc.apply_diff(other, diff)
:ok = Lorax.Doc.commit(other)
Lorax.Text.to_string(other_text)
#=> "one two"
```

To move between a version vector and frontiers use `Lorax.Doc.vv_to_frontiers/2` and
`Lorax.Doc.frontiers_to_vv/2`.
