# How to keep positions stable

An index such as "character 5" means something different once somebody inserts text before
it. A `Lorax.Cursor` anchors a position to the content instead, so it follows the text
through concurrent edits. Use it for carets, selections, comments and bookmarks.

```elixir
doc = Lorax.new_doc(peer_id: 1)
{:ok, text} = Lorax.Doc.get_text(doc, "t")
:ok = Lorax.Text.insert(text, 0, "Hello world")
:ok = Lorax.Doc.commit(doc)
```

## Create a cursor and resolve it later

Get a cursor for a position with `Lorax.Text.get_cursor/3`, edit the text, and ask the
document where the cursor is now with `Lorax.Doc.cursor_pos/2`:

```elixir
cursor = Lorax.Text.get_cursor(text, 6)

:ok = Lorax.Text.insert(text, 0, ">>> ")
:ok = Lorax.Doc.commit(doc)

{:ok, %{pos: pos}} = Lorax.Doc.cursor_pos(doc, cursor)
pos
#=> 10
```

The cursor pointed at the "w" of "world" and still does, now at index 10.

## Insert at the cursor

A cursor follows the character at its position. Text inserted exactly at the cursor goes in
front of that character, so the cursor moves after it:

```elixir
at = Lorax.Text.get_cursor(text, 4)

:ok = Lorax.Text.insert(text, 4, "**")
:ok = Lorax.Doc.commit(doc)

{:ok, %{pos: at_pos}} = Lorax.Doc.cursor_pos(doc, at)
at_pos
#=> 6
```

`Lorax.Text.get_cursor/3` takes an optional `side` (`:left`, `:middle`, `:right`) that is
stored in the cursor and reported by `Lorax.Doc.cursor_pos/2`.

## Send a cursor to another peer

A cursor is a binary. Encode it, send it, and wrap it back into a struct on the other side;
the other peer must have imported the content the cursor points at:

```elixir
wire = Lorax.Cursor.encode(cursor)
{:ok, same} = Lorax.Cursor.from_bytes(wire)

other = Lorax.Doc.from_snapshot!(Lorax.Doc.export!(doc))
{:ok, %{pos: remote_pos}} = Lorax.Doc.cursor_pos(other, same)
remote_pos
#=> 12
```

## Cursors in lists

`Lorax.List.get_cursor/3` and `Lorax.MovableList.get_cursor/3` work the same way for list
positions.

## Store the refreshed cursor

`cursor_pos/2` also returns an `:update` field. When the content a cursor was anchored to has
been deleted from history, for example by a shallow snapshot, `update` holds a replacement
cursor; store it in place of the old one. It is `nil` while the original still works.
