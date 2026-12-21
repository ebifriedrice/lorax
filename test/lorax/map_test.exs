defmodule Lorax.MapTest do
  use ExUnit.Case, async: true

  alias Lorax.{Doc, List, Map}

  defp new_map(peer_id \\ nil) do
    doc = if peer_id, do: Doc.new(peer_id: peer_id), else: Doc.new()
    {doc, Doc.get_map!(doc, "root")}
  end

  test "put, get, fetch and delete" do
    {_doc, map} = new_map()
    assert :ok = Map.put(map, "a", 1)
    assert Map.get(map, "a") == 1
    assert Map.fetch(map, "a") == {:ok, 1}
    assert Map.fetch(map, "missing") == :error
    assert Map.get(map, "missing") == nil

    assert :ok = Map.put(map, "n", nil)
    assert Map.fetch(map, "n") == {:ok, nil}

    assert :ok = Map.delete(map, "a")
    assert Map.get(map, "a") == nil
    assert :ok = Map.delete!(map, "never-there")
  end

  test "keys, values, size, to_map and clear" do
    {_doc, map} = new_map()
    Map.put!(map, "a", 1)
    Map.put!(map, "b", "two")

    assert Map.size(map) == 2
    assert Enum.sort(Map.keys(map)) == ["a", "b"]
    assert Enum.sort(Map.values(map), :asc) == [1, "two"]
    assert Map.to_map(map) == %{"a" => 1, "b" => "two"}

    assert :ok = Map.clear(map)
    assert Map.size(map) == 0
    assert Map.to_map(map) == %{}
  end

  test "nested containers" do
    {_doc, map} = new_map()
    assert {:ok, %Lorax.Map{} = child} = Map.put_container(map, "child", :map)
    Map.put!(child, "x", 1)
    assert %Lorax.Map{} = fetched = Map.get(map, "child")
    assert Map.get(fetched, "x") == 1

    list = Map.put_container!(map, "items", :list)
    assert %Lorax.List{} = list
    List.push!(list, "a")

    assert %Lorax.Text{} = Map.put_container!(map, "t", :text)
    assert %Lorax.Counter{} = Map.put_container!(map, "c", :counter)
    assert %Lorax.Tree{} = Map.put_container!(map, "tr", :tree)
    assert %Lorax.MovableList{} = Map.put_container!(map, "ml", :movable_list)

    assert %{"child" => %{"x" => 1}, "items" => ["a"]} = Map.deep_value(map)
    assert {:container_id, _} = Map.to_map(map)["child"]

    assert {:error, %Lorax.Error{kind: :invalid_argument}} = Map.put_container(map, "z", :nope)
  end

  test "get_or_create_container returns the existing child" do
    {_doc, map} = new_map()
    first = Map.get_or_create_container!(map, "m", :map)
    Map.put!(first, "k", "v")
    second = Map.get_or_create_container!(map, "m", :map)
    assert Map.get(second, "k") == "v"
  end

  test "Enumerable" do
    {_doc, map} = new_map()
    Map.put!(map, "a", 1)
    Map.put!(map, "b", 2)
    child = Map.put_container!(map, "c", :map)

    assert Enum.count(map) == 3
    assert map |> Enum.map(fn {k, _} -> k end) |> Enum.sort() == ["a", "b", "c"]
    assert {"c", %Lorax.Map{id: id}} = Enum.find(map, fn {k, _} -> k == "c" end)
    assert id == child.id
    assert Enum.into(map, %{}) |> Elixir.Map.take(["a", "b"]) == %{"a" => 1, "b" => 2}
    assert {"a", 1} in map
    refute {"zz", 1} in map
  end

  test "Access" do
    {_doc, map} = new_map()
    Map.put!(map, "a", 1)
    assert map["a"] == 1
    assert map["missing"] == nil
    assert get_in(map, ["a"]) == 1

    assert {1, ^map} = Access.get_and_update(map, "a", fn v -> {v, v + 1} end)
    assert Map.get(map, "a") == 2

    assert {2, ^map} = Access.pop(map, "a")
    assert Map.get(map, "a") == nil

    assert {nil, ^map} = Access.get_and_update(map, "a", fn _ -> :pop end)
  end

  test "large strings and binaries round trip" do
    {_doc, map} = new_map()
    big = String.duplicate("héllo", 200)
    Map.put!(map, "s", big)
    Map.put!(map, "b", {:binary, :binary.copy(<<7>>, 300)})
    assert Map.get(map, "s") == big
    assert Map.get(map, "b") == {:binary, :binary.copy(<<7>>, 300)}
  end

  test "two docs converge through updates, including nested containers" do
    {doc_a, map_a} = new_map(1)
    {doc_b, map_b} = new_map(2)

    Map.put!(map_a, "a", 1)
    child = Map.put_container!(map_a, "child", :map)
    Map.put!(child, "deep", [1, 2])
    Doc.commit(doc_a)

    Doc.import!(doc_b, Doc.export!(doc_a, {:updates, Doc.oplog_vv(doc_b)}))
    Map.put!(map_b, "b", 2)
    Doc.commit(doc_b)
    Doc.import!(doc_a, Doc.export!(doc_b, {:updates, Doc.oplog_vv(doc_a)}))

    expected = %{"a" => 1, "b" => 2, "child" => %{"deep" => [1, 2]}}
    assert Map.deep_value(map_a) == expected
    assert Map.deep_value(map_b) == expected
  end
end
