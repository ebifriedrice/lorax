# How to undo and redo

`Lorax.UndoManager` reverts the changes made by one peer, without touching what other peers
did. Create it after the document's peer id is settled, because it follows the id the
document has at that moment.

```elixir
doc = Lorax.new_doc(peer_id: 1)
{:ok, text} = Lorax.Doc.get_text(doc, "t")
undo = Lorax.UndoManager.new(doc)
```

## Undo and redo a commit

Every commit becomes an undo step, so commit after each logical edit. Commits made within
the merge interval (500 ms by default is not set here; see below) fold into one step:

```elixir
:ok = Lorax.UndoManager.set_merge_interval(undo, 0)

:ok = Lorax.Text.insert(text, 0, "abc")
:ok = Lorax.Doc.commit(doc)
:ok = Lorax.Text.insert(text, 3, "def")
:ok = Lorax.Doc.commit(doc)

{:ok, true} = Lorax.UndoManager.undo(undo)
Lorax.Text.to_string(text)
#=> "abc"
{:ok, true} = Lorax.UndoManager.redo(undo)
Lorax.Text.to_string(text)
#=> "abcdef"
```

`undo/1` returns `{:ok, false}` when there is nothing to undo. `can_undo?/1`, `can_redo?/1`,
`undo_count/1` and `redo_count/1` let you drive the state of an editor's buttons:

```elixir
{:ok, true} = Lorax.UndoManager.undo(undo)
{:ok, true} = Lorax.UndoManager.undo(undo)
Lorax.UndoManager.can_undo?(undo)
#=> false
Lorax.UndoManager.redo_count(undo)
#=> 2
```

## Group several edits into one step

Wrap edits in `group_start/1` and `group_end/1` to make them undo together:

```elixir
{:ok, true} = Lorax.UndoManager.redo(undo)
{:ok, true} = Lorax.UndoManager.redo(undo)
Lorax.UndoManager.clear(undo)

:ok = Lorax.UndoManager.group_start(undo)
:ok = Lorax.Text.insert(text, 0, "1")
:ok = Lorax.Doc.commit(doc)
:ok = Lorax.Text.insert(text, 1, "2")
:ok = Lorax.Doc.commit(doc)
:ok = Lorax.UndoManager.group_end(undo)

Lorax.UndoManager.undo_count(undo)
#=> 1
```

## Keep imports and some edits out of the history

Only local edits are undone; imports from other peers are never reverted. To keep some local
commits out as well, give them an origin and exclude that prefix:

```elixir
:ok = Lorax.UndoManager.add_exclude_origin_prefix(undo, "sync:")
:ok = Lorax.Text.insert(text, 0, "!")
:ok = Lorax.Doc.commit(doc, origin: "sync:auto")
Lorax.UndoManager.undo_count(undo)
#=> 1
```

`pause/1` and `resume/1` suspend recording for a stretch of code, and
`set_max_undo_steps/2` bounds the stack.
