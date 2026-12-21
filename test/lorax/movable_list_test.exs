defmodule Lorax.MovableListTest do
  use ExUnit.Case, async: true

  alias Lorax.{Doc, MovableList}

  defp new_list(peer_id \\ nil) do
    doc = if peer_id, do: Doc.new(peer_id: peer_id), else: Doc.new()
    {doc, Doc.get_movable_list!(doc, "ml")}
  end

  test "insert, push, get, pop, delete and size" do
    {_doc, list} = new_list()
    MovableList.push!(list, "b")
    MovableList.insert!(list, 0, "a")
    MovableList.push!(list, "c")

    assert MovableList.size(list) == 3
    assert MovableList.get(list, 1) == "b"
    assert MovableList.get(list, 9) == nil
    assert MovableList.to_list(list) == ["a", "b", "c"]

    assert {:ok, "c"} = MovableList.pop(list)
    assert :ok = MovableList.delete(list, 0)
    assert MovableList.to_list(list) == ["b"]
    assert :ok = MovableList.clear(list)
    assert {:ok, nil} = MovableList.pop(list)
  end

  test "set and move" do
    {_doc, list} = new_list()
    Enum.each(["a", "b", "c"], &MovableList.push!(list, &1))

    assert :ok = MovableList.set(list, 1, "B")
    assert MovableList.to_list(list) == ["a", "B", "c"]

    assert :ok = MovableList.move(list, 0, 2)
    assert MovableList.to_list(list) == ["B", "c", "a"]

    assert {:error, %Lorax.Error{kind: :out_of_bound}} = MovableList.move(list, 0, 9)
    assert {:error, %Lorax.Error{kind: :out_of_bound}} = MovableList.set(list, 9, "x")
    assert_raise Lorax.Error, fn -> MovableList.move!(list, 0, 9) end
  end

  test "out of bound delete returns a structured error" do
    {_doc, list} = new_list()
    assert {:error, %Lorax.Error{kind: :out_of_bound}} = MovableList.delete(list, 0)
  end

  test "nested containers including set_container" do
    {_doc, list} = new_list()
    map = MovableList.push_container!(list, :map)
    Lorax.Map.put!(map, "k", "v")
    MovableList.push!(list, 1)

    replaced = MovableList.set_container!(list, 1, :list)
    assert %Lorax.List{} = replaced
    Lorax.List.push!(replaced, "x")
    inserted = MovableList.insert_container!(list, 0, :map)
    assert %Lorax.Map{} = inserted

    assert MovableList.deep_value(list) == [%{}, %{"k" => "v"}, ["x"]]
    assert %Lorax.Map{} = MovableList.get(list, 1)
    assert {:ok, %Lorax.List{}} = MovableList.pop(list)
  end

  test "Enumerable" do
    {_doc, list} = new_list()
    Enum.each([1, 2, 3], &MovableList.push!(list, &1))

    assert Enum.count(list) == 3
    assert Enum.map(list, &(&1 + 1)) == [2, 3, 4]
    assert 3 in list
    assert Enum.into(list, []) == [1, 2, 3]
  end

  test "cursor and element id" do
    {_doc, list} = new_list(5)
    MovableList.push!(list, "a")
    MovableList.push!(list, "b")

    assert %Lorax.Cursor{bytes: bytes} = MovableList.get_cursor(list, 0, :right)
    assert is_binary(bytes)

    assert {5, _lamport} = id = MovableList.get_id_at(list, 0)
    MovableList.move!(list, 0, 1)
    assert MovableList.get_id_at(list, 1) == id
    assert MovableList.get_id_at(list, 9) == nil
  end

  test "two docs converge through updates, including moves" do
    {doc_a, list_a} = new_list(1)
    {doc_b, list_b} = new_list(2)

    Enum.each(["a", "b", "c"], &MovableList.push!(list_a, &1))
    Doc.commit(doc_a)
    Doc.import!(doc_b, Doc.export!(doc_a, {:updates, Doc.oplog_vv(doc_b)}))

    MovableList.move!(list_b, 0, 2)
    Doc.commit(doc_b)
    Doc.import!(doc_a, Doc.export!(doc_b, {:updates, Doc.oplog_vv(doc_a)}))

    assert MovableList.to_list(list_a) == ["b", "c", "a"]
    assert MovableList.to_list(list_b) == ["b", "c", "a"]
  end
end
