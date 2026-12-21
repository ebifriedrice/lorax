defmodule Lorax.TreeTest do
  use ExUnit.Case, async: true

  alias Lorax.{Doc, Tree}

  defp new_tree(peer \\ nil) do
    doc = if peer, do: Doc.new(peer_id: peer), else: Doc.new()
    {doc, Doc.get_tree!(doc, "tree")}
  end

  test "builds a hierarchy and reports structure" do
    {_doc, tree} = new_tree(1)
    a = Tree.create!(tree, nil)
    b = Tree.create!(tree, a)
    c = Tree.create!(tree, a)

    assert {1, _} = a
    assert Tree.roots(tree) == [a]
    assert Tree.children!(tree, a) == [b, c]
    assert Tree.children_num!(tree, a) == 2
    assert Tree.parent!(tree, b) == a
    assert Tree.parent!(tree, a) == nil
    assert Tree.contains?(tree, c)
    refute Tree.contains?(tree, {99, 0})
    assert {:error, %Lorax.Error{kind: :not_found}} = Tree.parent(tree, {99, 0})

    ids = tree |> Tree.nodes!() |> Enum.map(& &1.id) |> Enum.sort()
    assert ids == Enum.sort([a, b, c])
    assert %{id: ^b, parent: ^a, index: 0, fractional_index: fi} = hd(nodes_for(tree, b))
    assert is_binary(fi)
  end

  defp nodes_for(tree, id), do: Enum.filter(Tree.nodes!(tree), &(&1.id == id))

  test "move reparents and cycles are rejected" do
    {_doc, tree} = new_tree()
    a = Tree.create!(tree, nil)
    b = Tree.create!(tree, a)
    c = Tree.create!(tree, b)

    assert :ok = Tree.move(tree, c, nil)
    assert Tree.roots(tree) |> Enum.sort() == Enum.sort([a, c])
    assert Tree.parent!(tree, c) == nil

    assert {:error, %Lorax.Error{kind: :tree}} = Tree.move(tree, a, b)
    assert_raise Lorax.Error, fn -> Tree.move!(tree, a, a) end
    assert {:error, %Lorax.Error{kind: :invalid_argument}} = Tree.move(tree, :bad, nil)
  end

  test "delete removes a node and its subtree from the live view" do
    {_doc, tree} = new_tree()
    a = Tree.create!(tree, nil)
    b = Tree.create!(tree, a)

    assert :ok = Tree.delete(tree, a)
    assert Tree.roots(tree) == []
    assert Tree.contains?(tree, a)
    assert Tree.deleted?(tree, a) == {:ok, true}
    assert Tree.deleted?(tree, b) == {:ok, true}
    assert Tree.nodes!(tree) == []
    assert Tree.parent!(tree, a) == :deleted
  end

  test "node metadata is a map container" do
    {doc, tree} = new_tree()
    a = Tree.create!(tree, nil)
    meta = Tree.meta!(tree, a)

    assert %Lorax.Map{} = meta
    assert :ok = Lorax.Map.put(meta, "title", "Root")
    assert Lorax.Map.get(Tree.meta!(tree, a), "title") == "Root"
    assert {:error, %Lorax.Error{}} = Tree.meta(tree, {99, 0})

    assert [%{"meta" => %{"title" => "Root"}}] = Tree.deep_value(tree)
    assert Doc.get_deep_value(doc) |> Map.has_key?("tree")
  end

  test "fractional index controls sibling order" do
    {_doc, tree} = new_tree()
    assert :ok = Tree.disable_fractional_index(tree)
    assert {:error, %Lorax.Error{kind: :tree}} = Tree.create_at(tree, nil, 0)

    assert :ok = Tree.enable_fractional_index(tree, 0)
    a = Tree.create_at!(tree, nil, 0)
    b = Tree.create_at!(tree, nil, 1)
    c = Tree.create_at!(tree, nil, 1)
    assert Tree.roots(tree) == [a, c, b]

    assert :ok = Tree.move_to(tree, b, nil, 0)
    assert Tree.roots(tree) == [b, a, c]

    assert :ok = Tree.move_before(tree, c, b)
    assert Tree.roots(tree) == [c, b, a]

    assert :ok = Tree.move_after(tree, c, a)
    assert Tree.roots(tree) == [b, a, c]

    assert {:ok, fi} = Tree.fractional_index(tree, a)
    assert is_binary(fi)
    assert :ok = Tree.disable_fractional_index(tree)
    assert {:error, %Lorax.Error{kind: :tree}} = Tree.move_to(tree, a, nil, 0)
  end

  test "concurrent moves on two docs converge" do
    {doc1, t1} = new_tree(1)
    {doc2, t2} = new_tree(2)

    a = Tree.create!(t1, nil)
    b = Tree.create!(t1, nil)
    c = Tree.create!(t1, a)
    Doc.commit(doc1)
    Doc.import!(doc2, Doc.export!(doc1, :updates))

    assert Tree.contains?(t2, c)
    vv = Doc.oplog_vv(doc1)

    assert :ok = Tree.move(t1, c, b)
    Doc.commit(doc1)
    assert :ok = Tree.move(t2, c, nil)
    Doc.commit(doc2)

    Doc.import!(doc2, Doc.export!(doc1, {:updates, vv}))
    Doc.import!(doc1, Doc.export!(doc2, {:updates, vv}))

    sort = fn tree -> tree |> Tree.nodes!() |> Enum.sort_by(& &1.id) end
    assert sort.(t1) == sort.(t2)
    assert Tree.parent!(t1, c) == Tree.parent!(t2, c)
  end
end
