defmodule Lorax.EphemeralStoreTest do
  use ExUnit.Case, async: true

  alias Lorax.EphemeralStore

  test "set, get, delete and keys" do
    store = EphemeralStore.new(60_000)
    assert :ok = EphemeralStore.set(store, "cursor", %{"x" => 1, "y" => [1, 2]})
    assert :ok = EphemeralStore.set(store, "name", "ada")
    assert EphemeralStore.get(store, "cursor") == %{"x" => 1, "y" => [1, 2]}
    assert EphemeralStore.get(store, "missing") == nil
    assert Enum.sort(EphemeralStore.keys(store)) == ["cursor", "name"]
    assert EphemeralStore.get_all_states(store)["name"] == "ada"

    assert :ok = EphemeralStore.delete(store, "name")
    assert EphemeralStore.keys(store) == ["cursor"]
    assert {:error, %Lorax.Error{kind: :invalid_argument}} = EphemeralStore.set(store, "a", :atom)
  end

  test "encode and apply between two stores" do
    a = EphemeralStore.new(60_000)
    b = EphemeralStore.new(60_000)
    :ok = EphemeralStore.set(a, "k1", "v1")
    :ok = EphemeralStore.set(a, "k2", String.duplicate("x", 200))

    assert :ok = EphemeralStore.apply(b, EphemeralStore.encode(a, "k1"))
    assert EphemeralStore.get(b, "k1") == "v1"
    assert EphemeralStore.get(b, "k2") == nil

    all = EphemeralStore.encode_all(a)
    assert :ok = EphemeralStore.apply(b, all)
    assert EphemeralStore.get_all_states(b) == EphemeralStore.get_all_states(a)
  end

  test "applying garbage fails" do
    store = EphemeralStore.new(1000)
    assert {:error, %Lorax.Error{kind: :decode}} = EphemeralStore.apply(store, <<255, 1, 2>>)
  end

  test "outdated entries are removed" do
    store = EphemeralStore.new(1)
    :ok = EphemeralStore.set(store, "k", 1)
    Process.sleep(20)
    assert :ok = EphemeralStore.remove_outdated(store)
    assert EphemeralStore.keys(store) == []
  end
end
