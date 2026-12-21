defmodule Lorax.DocTest do
  use ExUnit.Case, async: true

  alias Lorax.Doc

  defp root(doc), do: Doc.get_map!(doc, "root")

  test "new doc has a peer id and inspects without the reference" do
    doc = Lorax.new_doc(peer_id: 42)
    assert Doc.peer_id(doc) == 42
    assert inspect(doc) == "#Lorax.Doc<peer: 42>"
    assert is_integer(Doc.peer_id(Doc.new()))
  end

  test "set_peer_id changes the peer id" do
    doc = Doc.new()
    assert :ok = Doc.set_peer_id(doc, 9)
    assert Doc.peer_id(doc) == 9
  end

  test "root containers are structs with ids" do
    doc = Doc.new()
    assert %Lorax.Map{id: "cid:root-m:Map"} = map = Doc.get_map!(doc, "m")
    assert inspect(map) == "#Lorax.Map<cid:root-m:Map>"
    assert %Lorax.List{} = Doc.get_list!(doc, "l")
    assert %Lorax.MovableList{} = Doc.get_movable_list!(doc, "ml")
    assert %Lorax.Text{} = Doc.get_text!(doc, "t")
    assert %Lorax.Tree{} = Doc.get_tree!(doc, "tr")
    assert %Lorax.Counter{} = Doc.get_counter!(doc, "c")
    assert {:error, %Lorax.Error{kind: :invalid_argument}} = Doc.get_map(doc, "")
  end

  test "values round trip through a map" do
    doc = Doc.new()
    map = root(doc)
    value = [1, 2.5, nil, true, false, "str", {:binary, <<0, 255>>}, %{"k" => ["v"]}]
    assert :ok = Lorax.Map.put(map, "v", value)
    assert Lorax.Map.get(map, "v") == value
    assert Lorax.Map.get(map, "missing") == nil
    assert {:error, %Lorax.Error{kind: :invalid_argument}} = Lorax.Map.put(map, "x", :atom)
    assert {:error, %Lorax.Error{kind: :invalid_argument}} = Lorax.Map.put(map, "x", <<255>>)
  end

  test "snapshot export and from_snapshot round trip" do
    doc = Doc.new(peer_id: 1)
    map = root(doc)
    :ok = Lorax.Map.put(map, "a", 1)
    :ok = Lorax.Map.put(map, "b", String.duplicate("x", 500))
    Doc.commit(doc, message: "init", timestamp: 1_700_000_000)

    snapshot = Doc.export!(doc, :snapshot)
    restored = Doc.from_snapshot!(snapshot)

    assert Doc.get_deep_value(restored) == Doc.get_deep_value(doc)
    assert Doc.oplog_vv(restored) == Doc.oplog_vv(doc)
    assert {:error, %Lorax.Error{kind: :decode}} = Doc.from_snapshot(<<1, 2, 3>>)
  end

  test "two docs converge through update exchange" do
    a = Doc.new(peer_id: 1)
    b = Doc.new(peer_id: 2)

    :ok = Lorax.Map.put(root(a), "from_a", "hello")
    Doc.commit(a)
    :ok = Lorax.Map.put(root(b), "from_b", "world")
    Doc.commit(b)

    a_update = Doc.export!(a, {:updates, Doc.oplog_vv(b)})
    b_update = Doc.export!(b, {:updates, Doc.oplog_vv(a)})

    assert {:ok, %{success: [_ | _], pending: nil}} = Doc.import(b, a_update, origin: "a")
    assert {:ok, _} = Doc.import(a, b_update)

    expected = %{"root" => %{"from_a" => "hello", "from_b" => "world"}}
    assert Doc.get_deep_value(a) == expected
    assert Doc.get_deep_value(b) == expected
    assert Doc.oplog_vv(a) == Doc.oplog_vv(b)
    assert Doc.oplog_frontiers(a) == Doc.oplog_frontiers(b)
    assert Doc.state_vv(a) == Doc.state_vv(b)
    assert [{_, _} | _] = Doc.state_frontiers(a)
  end

  test "import_batch applies several blobs" do
    a = Doc.new(peer_id: 1)
    map = root(a)
    :ok = Lorax.Map.put(map, "n", 1)
    Doc.commit(a)
    first = Doc.export!(a)
    :ok = Lorax.Map.put(map, "n", 2)
    Doc.commit(a)
    second = Doc.export!(a, {:updates, %{1 => 1}})

    b = Doc.new(peer_id: 2)
    assert {:ok, %{success: [_ | _]}} = Doc.import_batch(b, [second, first])
    assert Doc.get_deep_value(b) == Doc.get_deep_value(a)
  end

  test "other export modes produce importable data" do
    doc = Doc.new(peer_id: 1)
    map = root(doc)

    for i <- 1..5 do
      :ok = Lorax.Map.put(map, "k#{i}", i)
      :ok = Doc.commit(doc)
    end

    frontiers = Doc.oplog_frontiers(doc)

    for mode <- [
          {:shallow_snapshot, frontiers},
          {:state_only, frontiers},
          {:state_only, nil},
          {:snapshot_at, frontiers},
          {:updates_in_range, [{1, 0, 3}]},
          :updates
        ] do
      assert {:ok, bin} = Doc.export(doc, mode), "mode #{inspect(mode)}"
      assert is_binary(bin)
    end

    assert {:error, %Lorax.Error{kind: :invalid_argument}} = Doc.export(doc, :bogus)
  end

  test "large exports are zero-copy resource binaries and round trip" do
    doc = Doc.new(peer_id: 1)
    map = root(doc)
    big = :crypto.strong_rand_bytes(200_000) |> Base.encode64()
    :ok = Lorax.Map.put(map, "big", big)
    Doc.commit(doc)

    bin = Doc.export!(doc, :snapshot)
    assert byte_size(bin) > 64
    # A resource binary reports the size of its resource handle, not of the Rust buffer, while
    # a regular (copied) refc binary reports its full size.
    assert :binary.referenced_byte_size(bin) < byte_size(bin)
    copied = :binary.copy(bin)
    assert :binary.referenced_byte_size(copied) == byte_size(copied)
    assert copied == bin

    restored = Doc.from_snapshot!(bin)
    assert Lorax.Map.get(root(restored), "big") == big

    # A large string value read back is also a resource binary sharing Rust memory.
    value = Lorax.Map.get(root(doc), "big")
    assert :binary.referenced_byte_size(value) < byte_size(value)

    # Importing a sub-binary works without a copy.
    padded = <<0, 0, 0>> <> bin
    sub = binary_part(padded, 3, byte_size(bin))
    other = Doc.new(peer_id: 2)
    assert {:ok, _} = Doc.import(other, sub)
    assert Doc.get_deep_value(other) == Doc.get_deep_value(doc)
  end

  test "small exports are copied into heap binaries" do
    doc = Doc.new()
    bin = Doc.export!(doc, {:updates, %{}})
    assert byte_size(bin) < 64
    assert :binary.referenced_byte_size(bin) >= byte_size(bin)
  end
end
