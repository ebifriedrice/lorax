# How to work with trees

`Lorax.Tree` stores a forest of nodes whose subtrees can be moved, which suits outlines,
file systems and document structures. Nodes are identified by `{peer, counter}` tuples, and
each node owns a `Lorax.Map` for its data.

```elixir
doc = Lorax.new_doc(peer_id: 1)
{:ok, tree} = Lorax.Doc.get_tree(doc, "outline")
```

## Create nodes

Pass `nil` as the parent for a root-level node and a node id for a child:

```elixir
{:ok, root} = Lorax.Tree.create(tree, nil)
{:ok, first} = Lorax.Tree.create(tree, root)
{:ok, second} = Lorax.Tree.create(tree, root)

Lorax.Tree.children(tree, root) == {:ok, [first, second]}
#=> true
Lorax.Tree.parent(tree, first) == {:ok, root}
#=> true
```

To place a node at a given sibling position, use `Lorax.Tree.create_at/3`:

```elixir
{:ok, zeroth} = Lorax.Tree.create_at(tree, root, 0)
Lorax.Tree.children(tree, root) == {:ok, [zeroth, first, second]}
#=> true
```

## Store data on a node

Every node has a metadata map:

```elixir
{:ok, meta} = Lorax.Tree.meta(tree, root)
:ok = Lorax.Map.put(meta, "title", "Root")
Lorax.Map.get(meta, "title")
#=> "Root"
```

## Move and delete nodes

Move a node under another parent, or next to a sibling. A move that would make a node its own
ancestor fails with an error of kind `:tree`:

```elixir
:ok = Lorax.Tree.move(tree, second, first)
Lorax.Tree.children(tree, first) == {:ok, [second]}
#=> true

{:error, %Lorax.Error{kind: kind}} = Lorax.Tree.move(tree, root, second)
kind
#=> :tree

:ok = Lorax.Tree.move_before(tree, second, zeroth)
Lorax.Tree.children(tree, root) == {:ok, [second, zeroth, first]}
#=> true

:ok = Lorax.Tree.delete(tree, zeroth)
Lorax.Tree.deleted?(tree, zeroth)
#=> {:ok, true}
```

## Read the whole tree

`Lorax.Tree.deep_value/1` returns the nested structure with each node's metadata, and
`Lorax.Tree.nodes/1` lists every live node id:

```elixir
:ok = Lorax.Doc.commit(doc)
{:ok, ids} = Lorax.Tree.nodes(tree)
length(ids)
#=> 3
```

## Subscribe to tree changes

Subscribe to the tree container and match on `{:tree, items}` diffs. Each item has an
`:action` of `:create`, `:move` or `:delete`, the `:target` id and, for creates and moves,
the new `:parent` and `:index`:

```elixir
{:ok, sub} = Lorax.Events.subscribe(tree)
{:ok, added} = Lorax.Tree.create(tree, nil)
:ok = Lorax.Doc.commit(doc)

receive do
  {:lorax_event, id, %Lorax.Event{events: [%{diff: {:tree, [item]}}]}} when id == sub.id ->
    {item.action, item.target == added, item.parent}
after
  1000 -> :timeout
end
#=> {:create, true, nil}
```
