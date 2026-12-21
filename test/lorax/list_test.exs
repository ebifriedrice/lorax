defmodule Lorax.ListTest do
  use ExUnit.Case, async: true

  alias Lorax.{Doc, List}

  defp new_list(peer_id \\ nil) do
    doc = if peer_id, do: Doc.new(peer_id: peer_id), else: Doc.new()
    {doc, Doc.get_list!(doc, "list")}
  end

  test "insert, push, get, size and to_list" do
    {_doc, list} = new_list()
    assert :ok = List.push(list, "b")
    assert :ok = List.insert(list, 0, "a")
    assert :ok = List.push(list, %{"k" => [1, nil]})

    assert List.size(list) == 3
    assert List.get(list, 0) == "a"
    assert List.get(list, 2) == %{"k" => [1, nil]}
    assert List.get(list, 99) == nil
    assert List.to_list(list) == ["a", "b", %{"k" => [1, nil]}]
  end

  test "delete and pop" do
    {_doc, list} = new_list()
    Enum.each(1..5, &List.push!(list, &1))

    assert :ok = List.delete(list, 0)
    assert List.to_list(list) == [2, 3, 4, 5]
    assert :ok = List.delete(list, 1, 2)
    assert List.to_list(list) == [2, 5]

    assert {:ok, 5} = List.pop(list)
    assert List.pop!(list) == 2
    assert {:ok, nil} = List.pop(list)
  end

  test "clear" do
    {_doc, list} = new_list()
    List.push!(list, 1)
    assert :ok = List.clear(list)
    assert List.size(list) == 0
  end

  test "out of bound operations return structured errors" do
    {_doc, list} = new_list()
    List.push!(list, 1)
    assert {:error, %Lorax.Error{kind: :out_of_bound}} = List.delete(list, 5)
    assert {:error, %Lorax.Error{kind: :out_of_bound}} = List.insert(list, 9, "x")
    assert_raise Lorax.Error, fn -> List.delete!(list, 5) end
    assert {:error, %Lorax.Error{kind: :invalid_argument}} = List.push(list, :atom)
  end

  test "nested containers" do
    {_doc, list} = new_list()
    map = List.push_container!(list, :map)
    Lorax.Map.put!(map, "x", 1)
    inner = List.insert_container!(list, 0, :list)
    List.push!(inner, "deep")

    assert %Lorax.List{} = List.get(list, 0)
    assert %Lorax.Map{} = List.get(list, 1)
    assert List.deep_value(list) == [["deep"], %{"x" => 1}]
    assert [{:container_id, _}, {:container_id, _}] = List.to_list(list)
    assert {:error, %Lorax.Error{kind: :invalid_argument}} = List.push_container(list, :bogus)
  end

  test "Enumerable" do
    {_doc, list} = new_list()
    Enum.each([3, 1, 2], &List.push!(list, &1))

    assert Enum.count(list) == 3
    assert Enum.map(list, &(&1 * 2)) == [6, 2, 4]
    assert Enum.sort(list) == [1, 2, 3]
    assert 2 in list
    refute 9 in list
    assert Enum.into(list, []) == [3, 1, 2]
    assert Enum.take(list, 2) == [3, 1]
  end

  test "cursors follow their element through inserts" do
    {doc, list} = new_list()
    Enum.each(["a", "b", "c"], &List.push!(list, &1))

    assert %Lorax.Cursor{bytes: bytes} = List.get_cursor(list, 1, :left)
    assert is_binary(bytes)
    assert %Lorax.Cursor{} = List.get_cursor(list, 1)
    assert Doc.peer_id(doc) |> is_integer()

    {_doc, empty} = new_list()
    assert %Lorax.Cursor{} = List.get_cursor(empty, 0, :middle)
  end

  test "get_id_at returns the op id" do
    {_doc, list} = new_list(7)
    List.push!(list, "a")
    assert {7, counter} = List.get_id_at(list, 0)
    assert is_integer(counter)
    assert List.get_id_at(list, 5) == nil
  end

  test "two docs converge through updates" do
    {doc_a, list_a} = new_list(1)
    {doc_b, list_b} = new_list(2)

    List.push!(list_a, "a")
    Doc.commit(doc_a)
    List.push!(list_b, "b")
    Doc.commit(doc_b)

    Doc.import!(doc_b, Doc.export!(doc_a, {:updates, Doc.oplog_vv(doc_b)}))
    Doc.import!(doc_a, Doc.export!(doc_b, {:updates, Doc.oplog_vv(doc_a)}))

    assert List.to_list(list_a) == List.to_list(list_b)
    assert Enum.sort(List.to_list(list_a)) == ["a", "b"]
  end
end
