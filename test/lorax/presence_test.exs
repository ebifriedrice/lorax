defmodule Lorax.PresenceTest do
  use ExUnit.Case, async: true

  import Lorax.TestHelpers

  alias Lorax.Presence

  defp start_instance(opts \\ []) do
    name = unique_name()
    start_supervised!({Lorax, [name: name] ++ opts})
    name
  end

  test "put, get, list and delete" do
    lorax = start_instance()
    {:ok, room} = Presence.open(lorax, "room:1")
    assert {:ok, ^room} = Presence.open(lorax, "room:1")
    assert Presence.whereis(lorax, "room:1") == room

    assert Presence.list(room) == %{}
    assert :ok = Presence.put(room, "alice", %{"cursor" => 3})
    assert :ok = Presence.put(room, "bob", "typing")
    assert Presence.get(room, "alice") == %{"cursor" => 3}
    assert Presence.get(room, "nobody") == nil
    assert Presence.list(room) == %{"alice" => %{"cursor" => 3}, "bob" => "typing"}

    assert :ok = Presence.delete(room, "alice")
    assert :ok = Presence.delete(room, "alice")
    assert Presence.list(room) == %{"bob" => "typing"}
  end

  test "subscribers are told what changed" do
    lorax = start_instance()
    {:ok, room} = Presence.open(lorax, "room:1")
    :ok = Presence.subscribe(room)

    Presence.put(room, "alice", 1)
    assert_receive {:lorax_presence, "room:1", %{added: ["alice"], updated: [], removed: []}}
    Presence.put(room, "alice", 2)
    assert_receive {:lorax_presence, "room:1", %{added: [], updated: ["alice"], removed: []}}
    Presence.delete(room, "alice")
    assert_receive {:lorax_presence, "room:1", %{added: [], updated: [], removed: ["alice"]}}

    :ok = Presence.unsubscribe(room)
    Presence.put(room, "bob", 1)
    refute_receive {:lorax_presence, _, _}, 50
  end

  test "a dead subscriber is dropped" do
    lorax = start_instance()
    {:ok, room} = Presence.open(lorax, "room:1")
    sub = spawn(fn -> receive do: (:stop -> :ok) end)
    :ok = Presence.subscribe(room, sub)
    ref = Process.monitor(sub)
    send(sub, :stop)
    assert_receive {:DOWN, ^ref, _, _, _}
    eventually(fn -> :sys.get_state(room).subscribers == %{} end)
  end

  test "an entry goes away when its owner exits" do
    lorax = start_instance()
    {:ok, room} = Presence.open(lorax, "room:1")
    Presence.subscribe(room)

    owner = spawn(fn -> receive do: (:stop -> :ok) end)
    :ok = Presence.put(room, "carol", %{"online" => true}, owner: owner)
    assert Presence.list(room) == %{"carol" => %{"online" => true}}
    assert_receive {:lorax_presence, _, %{added: ["carol"]}}

    send(owner, :stop)
    assert_receive {:lorax_presence, _, %{removed: ["carol"]}}
    assert Presence.list(room) == %{}
  end

  test "putting without an owner releases a previous owner" do
    lorax = start_instance()
    {:ok, room} = Presence.open(lorax, "room:1")
    owner = spawn(fn -> receive do: (:stop -> :ok) end)
    Presence.put(room, "k", 1, owner: owner)
    Presence.put(room, "k", 2)
    ref = Process.monitor(owner)
    send(owner, :stop)
    assert_receive {:DOWN, ^ref, _, _, _}
    assert Presence.get(room, "k") == 2
  end

  test "entries expire and are swept" do
    lorax = start_instance()
    {:ok, room} = Presence.open(lorax, "room:1", timeout: 20, sweep_interval: :infinity)
    Presence.put(room, "old", 1)
    Process.sleep(40)
    assert :ok = Presence.sweep(room)
    assert Presence.list(room) == %{}
  end

  test "the periodic sweep removes expired entries by itself" do
    lorax = start_instance()
    {:ok, room} = Presence.open(lorax, "room:1", timeout: 10, sweep_interval: 10)
    Presence.subscribe(room)
    Presence.put(room, "old", 1)
    assert_receive {:lorax_presence, _, %{removed: ["old"]}}, 2_000
  end

  test "entries with a living owner are refreshed and do not expire" do
    lorax = start_instance()
    {:ok, room} = Presence.open(lorax, "room:1", timeout: 60, sweep_interval: 10)
    Presence.put(room, "alive", 1, owner: self())
    Process.sleep(250)
    assert Presence.get(room, "alive") == 1
  end

  test "the timeout falls back to the configuration" do
    lorax = start_instance(presence: [timeout: 1234])
    {:ok, room} = Presence.open(lorax, "a")
    assert :sys.get_state(room).timeout == 1234
    {:ok, room} = Presence.open(lorax, "b", timeout: 99)
    assert :sys.get_state(room).timeout == 99

    other = start_instance()
    {:ok, room} = Presence.open(other, "a")
    assert :sys.get_state(room).timeout == Lorax.Config.get(:ephemeral_timeout)
  end

  test "close stops the server" do
    lorax = start_instance()
    {:ok, room} = Presence.open(lorax, "room:1")
    ref = Process.monitor(room)
    assert :ok = Presence.close(lorax, "room:1")
    assert_receive {:DOWN, ^ref, _, _, _}
    assert Presence.whereis(lorax, "room:1") == nil
  end

  describe "two servers sharing a scope" do
    setup do
      scope = unique_name("Lorax.TestScope")
      a = unique_name("Lorax.TestA")
      b = unique_name("Lorax.TestB")
      start_supervised!(Supervisor.child_spec({Lorax, name: a, scope: scope}, id: :a))
      start_supervised!(Supervisor.child_spec({Lorax, name: b, scope: scope}, id: :b))
      {:ok, a: a, b: b}
    end

    test "entries sync in both directions", %{a: a, b: b} do
      {:ok, pa} = Presence.open(a, "room")
      {:ok, pb} = Presence.open(b, "room")
      Presence.subscribe(pb)

      Presence.put(pa, "alice", %{"x" => 1})
      assert_receive {:lorax_presence, "room", %{added: ["alice"]}}
      assert Presence.get(pb, "alice") == %{"x" => 1}

      Presence.put(pb, "bob", "b")
      eventually(fn -> Presence.get(pa, "bob") == "b" end)

      Process.sleep(3)
      Presence.delete(pa, "alice")
      eventually(fn -> Presence.get(pb, "alice") == nil end)
    end

    test "a newcomer receives the existing state", %{a: a, b: b} do
      {:ok, pa} = Presence.open(a, "room")
      Presence.put(pa, "alice", 1)
      Presence.put(pa, "bob", 2)

      {:ok, pb} = Presence.open(b, "room")
      eventually(fn -> Presence.list(pb) == %{"alice" => 1, "bob" => 2} end)
    end

    test "an owner's death is seen on the other server", %{a: a, b: b} do
      {:ok, pa} = Presence.open(a, "room")
      {:ok, pb} = Presence.open(b, "room")
      owner = spawn(fn -> receive do: (:stop -> :ok) end)
      Presence.put(pa, "carol", 1, owner: owner)
      eventually(fn -> Presence.get(pb, "carol") == 1 end)
      Process.sleep(3)
      send(owner, :stop)
      eventually(fn -> Presence.get(pb, "carol") == nil end)
    end

    test "cluster: false isolates a server", %{a: a, b: b} do
      {:ok, pa} = Presence.open(a, "room", cluster: false)
      {:ok, pb} = Presence.open(b, "room")
      Presence.put(pa, "alice", 1)
      assert Presence.get(pb, "alice") == nil
    end
  end
end
