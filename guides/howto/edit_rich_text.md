# How to edit rich text

`Lorax.Text` stores plain text with marks (bold, links and so on) attached to ranges. This
guide covers creating marks, choosing how they grow, reading and writing Quill-style deltas,
and replacing a text with a new version.

```elixir
doc = Lorax.new_doc(peer_id: 1)
{:ok, text} = Lorax.Doc.get_text(doc, "body")
```

## Configure how marks expand

Say how each style behaves when someone types at its edge. Do this before creating the marks,
once per document. The options are `:after` (grows when typing right after it), `:before`,
`:both` and `:none`:

```elixir
:ok = Lorax.Text.configure_styles(doc, %{"bold" => :after, "link" => :none})
```

## Mark a range

Positions count Unicode code points. Mark the first five characters bold:

```elixir
:ok = Lorax.Text.insert(text, 0, "Hello world")
:ok = Lorax.Text.mark(text, 0, 5, "bold", true)
:ok = Lorax.Text.mark(text, 6, 11, "link", "https://loro.dev")

Lorax.Text.to_delta(text)
#=> [%{attributes: %{"bold" => true}, insert: "Hello"}, %{insert: " "}, %{attributes: %{"link" => "https://loro.dev"}, insert: "world"}]
```

Remove a mark from a range with `unmark/4`:

```elixir
:ok = Lorax.Text.unmark(text, 0, 5, "bold")
Lorax.Text.to_delta(text)
#=> [%{insert: "Hello "}, %{attributes: %{"link" => "https://loro.dev"}, insert: "world"}]
```

## Apply a delta

To integrate with an editor that speaks Quill deltas, apply them directly. `retain` skips
code points, `delete` removes them and `insert` adds text, optionally with attributes:

```elixir
:ok =
  Lorax.Text.apply_delta(text, [
    %{retain: 5},
    %{delete: 1},
    %{insert: ", ", attributes: %{"bold" => true}}
  ])

Lorax.Text.to_string(text)
#=> "Hello, world"
```

## Replace the whole text with a new version

When you only have the new full string, for example from a plain text field, use `update/2`.
It diffs against the current text and applies only the difference, so concurrent edits by
other peers still merge sensibly:

```elixir
:ok = Lorax.Text.update(text, "Hello, brave new world")
Lorax.Text.to_string(text)
#=> "Hello, brave new world"
```

`update_by_line/2` does the same one line at a time, which is faster on large documents and
coarser.

## Address text by bytes or UTF-16 units

Browsers count UTF-16 units and many Elixir APIs count bytes. The `_utf8` and `_utf16`
variants and `convert_pos/4` bridge them:

```elixir
:ok = Lorax.Text.update(text, "héllo")
Lorax.Text.length(text)
#=> 5
Lorax.Text.length(text, :utf8)
#=> 6
Lorax.Text.convert_pos(text, 2, :unicode, :utf8)
#=> 3
:ok = Lorax.Text.insert_utf8(text, 3, "!")
Lorax.Text.to_string(text)
#=> "hé!llo"
```

For the exact semantics of each function see the `Lorax.Text` reference.
