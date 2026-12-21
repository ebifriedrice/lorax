# Your first collaborative document

In this tutorial you will build a small shared document, give a copy of it to a second peer,
let both of them edit it independently, and watch the two copies converge. It takes about
ten minutes. You will need Elixir 1.17 or newer, a Rust toolchain (the native library is
compiled when you first build the project) and a project that depends on Lorax:

```text
mix new collab
cd collab
```

Add Lorax to `deps` in `mix.exs`, then fetch and compile it:

```text
mix deps.get
mix compile
```

Open an `iex -S mix` session and follow along. Each step shows the code to type and, after
`#=>`, the value you should see.

## Step 1: create a document

A document belongs to one peer, and every peer has a numeric id. Create a document and give
it peer id 1:

```elixir
alice = Lorax.new_doc(peer_id: 1)
Lorax.Doc.peer_id(alice)
#=> 1
```

## Step 2: add some content

A document is a tree of named containers. Ask it for a map called `"meta"`, a text called
`"body"` and a list called `"tags"`, and put something in each:

```elixir
{:ok, meta} = Lorax.Doc.get_map(alice, "meta")
:ok = Lorax.Map.put(meta, "title", "Trip notes")

{:ok, body} = Lorax.Doc.get_text(alice, "body")
:ok = Lorax.Text.insert(body, 0, "Pack the tent.")

{:ok, tags} = Lorax.Doc.get_list(alice, "tags")
:ok = Lorax.List.push(tags, "outdoors")
```

Each container reads back what you wrote:

```elixir
Lorax.Map.get(meta, "title")
#=> "Trip notes"
Lorax.Text.to_string(body)
#=> "Pack the tent."
Lorax.List.to_list(tags)
#=> ["outdoors"]
```

## Step 3: commit

Edits are staged until you commit them. Commit with a message, then look at the whole
document at once:

```elixir
:ok = Lorax.Doc.commit(alice, message: "first draft")
Lorax.Doc.get_deep_value(alice)
#=> %{"body" => "Pack the tent.", "meta" => %{"title" => "Trip notes"}, "tags" => ["outdoors"]}
```

## Step 4: give a copy to a second peer

Create a second document with peer id 2. Export Alice's document as a snapshot, which is a
binary, and import it into Bob's:

```elixir
bob = Lorax.new_doc(peer_id: 2)
snapshot = Lorax.Doc.export!(alice, :snapshot)
is_binary(snapshot)
#=> true

{:ok, _status} = Lorax.Doc.import(bob, snapshot)
Lorax.Doc.get_deep_value(bob) == Lorax.Doc.get_deep_value(alice)
#=> true
```

The two documents are now identical, but they are separate: from here on each one only
changes when you edit it or import into it.

## Step 5: edit both copies

Alice appends to the text and adds a tag. At the same time Bob inserts a word at the start
of the text and adds a different tag:

```elixir
:ok = Lorax.Text.insert(body, 14, " Bring a map.")
:ok = Lorax.List.push(tags, "camping")
:ok = Lorax.Doc.commit(alice)

{:ok, bob_body} = Lorax.Doc.get_text(bob, "body")
{:ok, bob_tags} = Lorax.Doc.get_list(bob, "tags")
:ok = Lorax.Text.insert(bob_body, 0, "TODO: ")
:ok = Lorax.List.push(bob_tags, "hiking")
:ok = Lorax.Doc.commit(bob)

Lorax.Text.to_string(body)
#=> "Pack the tent. Bring a map."
Lorax.Text.to_string(bob_body)
#=> "TODO: Pack the tent."
```

Neither peer knows about the other's edit yet.

## Step 6: exchange updates

Ask each peer which operations it already has with `Lorax.Doc.oplog_vv/1`, then export from
the other side only what is missing, and import it:

```elixir
for_bob = Lorax.Doc.export!(alice, {:updates, Lorax.Doc.oplog_vv(bob)})
for_alice = Lorax.Doc.export!(bob, {:updates, Lorax.Doc.oplog_vv(alice)})

{:ok, _} = Lorax.Doc.import(bob, for_bob)
{:ok, _} = Lorax.Doc.import(alice, for_alice)
```

## Step 7: see the result

Both peers now show the same document, with both edits merged:

```elixir
Lorax.Text.to_string(body)
#=> "TODO: Pack the tent. Bring a map."
Lorax.Text.to_string(bob_body)
#=> "TODO: Pack the tent. Bring a map."
Lorax.Doc.get_deep_value(alice) == Lorax.Doc.get_deep_value(bob)
#=> true
```

Both tags are there too. The order of concurrent list inserts is decided by Loro, and it is
the same on both sides:

```elixir
Lorax.List.to_list(tags) == Lorax.List.to_list(bob_tags)
#=> true
Enum.sort(Lorax.List.to_list(tags))
#=> ["camping", "hiking", "outdoors"]
```

You created two documents, edited them independently and merged them without any conflict
handling code. The next tutorial, [A shared document across processes](shared_document_across_processes.html),
puts each peer in its own process and lets them update each other automatically.
