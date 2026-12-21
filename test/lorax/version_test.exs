defmodule Lorax.VersionTest do
  use ExUnit.Case, async: true

  alias Lorax.{Doc, Frontiers, VersionVector}

  defp doc_with_edit(peer) do
    doc = Doc.new(peer_id: peer)
    :ok = Lorax.Map.put(Doc.get_map!(doc, "m"), "k", 1)
    Doc.commit(doc)
    doc
  end

  test "version vector encode/decode round trip" do
    vv = Doc.oplog_vv(doc_with_edit(7))
    assert vv == %{7 => 1}
    bin = VersionVector.encode(vv)
    assert is_binary(bin)
    assert {:ok, ^vv} = VersionVector.decode(bin)
    assert VersionVector.decode!(VersionVector.encode(%{})) == %{}
  end

  test "frontiers encode/decode round trip" do
    frontiers = Doc.oplog_frontiers(doc_with_edit(7))
    assert frontiers == [{7, 0}]
    assert {:ok, ^frontiers} = frontiers |> Frontiers.encode() |> Frontiers.decode()
  end

  test "decoding garbage fails with a decode error" do
    assert {:error, %Lorax.Error{kind: :decode}} = VersionVector.decode(<<255, 255, 255>>)
    assert {:error, %Lorax.Error{}} = Frontiers.decode(<<255, 255, 255>>)
    assert_raise Lorax.Error, fn -> VersionVector.decode!(<<255, 255, 255>>) end
  end

  test "compare, merge and includes?" do
    a = %{1 => 3, 2 => 1}
    b = %{1 => 2, 2 => 1}
    c = %{3 => 1}

    assert VersionVector.compare(a, a) == :eq
    assert VersionVector.compare(b, a) == :lt
    assert VersionVector.compare(a, b) == :gt
    assert VersionVector.compare(a, c) == :concurrent
    assert VersionVector.compare(%{}, %{1 => 0}) == :eq

    assert VersionVector.merge(a, c) == %{1 => 3, 2 => 1, 3 => 1}
    assert VersionVector.includes?(a, b)
    refute VersionVector.includes?(b, a)
    refute VersionVector.includes?(a, c)
  end
end
