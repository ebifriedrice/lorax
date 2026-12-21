defmodule Lorax.EventsTest do
  use ExUnit.Case, async: true

  alias Lorax.{Doc, Events, Event}

  defp commit_put(doc, map, key, value) do
    :ok = Lorax.Map.put(map, key, value)
    Doc.commit(doc)
  end

  test "root subscription reports local map puts" do
    doc = Doc.new()
    map = Doc.get_map!(doc, "root")
    {:ok, %Lorax.Subscription{id: id} = sub} = Events.subscribe(doc)

    commit_put(doc, map, "k", "v")

    assert_receive {:lorax_event, ^id,
                    %Event{by: :local, events: [%{diff: {:map, %{"k" => "v"}}} = e]}}

    assert e.target == "cid:root-root:Map"
    assert :ok = Events.unsubscribe(sub)
  end

  test "no event is delivered before commit" do
    doc = Doc.new()
    map = Doc.get_map!(doc, "root")
    {:ok, _sub} = Events.subscribe(doc)
    :ok = Lorax.Map.put(map, "k", 1)
    refute_receive {:lorax_event, _, _}, 100
  end

  test "commit origin is reported" do
    doc = Doc.new()
    map = Doc.get_map!(doc, "root")
    {:ok, _sub} = Events.subscribe(doc)
    :ok = Lorax.Map.put(map, "k", 1)
    Doc.commit(doc, origin: "me")
    assert_receive {:lorax_event, _, %Event{origin: "me"}}
  end

  test "import on another doc is reported as :import" do
    a = Doc.new()
    b = Doc.new()
    {:ok, %{id: id} = sub} = Events.subscribe(b)

    commit_put(a, Doc.get_map!(a, "root"), "x", 1)
    Doc.import!(b, Doc.export!(a, :snapshot))

    assert_receive {:lorax_event, ^id,
                    %Event{by: :import, events: [%{diff: {:map, %{"x" => 1}}}]}}

    assert :ok = Events.unsubscribe(sub)
  end

  test "container subscription only sees that container" do
    doc = Doc.new()
    m1 = Doc.get_map!(doc, "m1")
    m2 = Doc.get_map!(doc, "m2")
    {:ok, %{id: id} = sub} = Events.subscribe(m1)

    :ok = Lorax.Map.put(m2, "ignored", 1)
    :ok = Lorax.Map.put(m1, "seen", 2)
    Doc.commit(doc)

    assert_receive {:lorax_event, ^id,
                    %Event{
                      current_target: "cid:root-m1:Map",
                      events: [%{diff: {:map, %{"seen" => 2}}}]
                    }}

    {:ok, %{id: id2} = sub2} = Events.subscribe(doc, m2, self())
    :ok = Lorax.Map.put(m2, "again", 3)
    Doc.commit(doc)
    assert_receive {:lorax_event, ^id2, %Event{}}

    assert :ok = Events.unsubscribe(sub)
    assert :ok = Events.unsubscribe(sub2)
  end

  test "local updates converge when imported elsewhere" do
    a = Doc.new()
    b = Doc.new()
    {:ok, %{id: id} = sub} = Events.subscribe_local_update(a)

    commit_put(a, Doc.get_map!(a, "root"), "k", String.duplicate("v", 200))
    assert_receive {:lorax_local_update, ^id, update} when is_binary(update)

    Doc.import!(b, update)
    assert Doc.get_deep_value(b) == Doc.get_deep_value(a)
    assert :ok = Events.unsubscribe(sub)
  end

  test "events reach a process owning another doc" do
    parent = self()

    owner =
      spawn_link(fn ->
        b = Doc.new()
        {:ok, %{id: id}} = Events.subscribe(b)
        send(parent, {:ready, self()})

        receive do
          {:import, bytes} ->
            Doc.import!(b, bytes)

            receive do
              {:lorax_event, ^id, %Event{by: :import}} -> send(parent, :got_event)
            after
              2000 -> send(parent, :timeout)
            end
        end
      end)

    assert_receive {:ready, ^owner}
    a = Doc.new()
    commit_put(a, Doc.get_map!(a, "root"), "k", 1)
    send(owner, {:import, Doc.export!(a, :snapshot)})
    assert_receive :got_event, 3000
  end

  test "subscribing another pid delivers there" do
    doc = Doc.new()
    me = self()
    pid = spawn_link(fn -> receive(do: (msg -> send(me, {:forwarded, msg}))) end)
    {:ok, %{id: id} = sub} = Events.subscribe(doc, pid)
    commit_put(doc, Doc.get_map!(doc, "root"), "k", 1)
    assert_receive {:forwarded, {:lorax_event, ^id, %Event{}}}
    assert :ok = Events.unsubscribe(sub)
  end

  test "unsubscribe stops delivery" do
    doc = Doc.new()
    map = Doc.get_map!(doc, "root")
    {:ok, sub} = Events.subscribe(doc)
    assert :ok = Events.unsubscribe(sub)
    commit_put(doc, map, "k", 1)
    refute_receive {:lorax_event, _, _}, 150
  end

  test "discarding the subscription struct does not cancel it" do
    doc = Doc.new()
    map = Doc.get_map!(doc, "root")
    {:ok, _} = Events.subscribe(doc)
    :erlang.garbage_collect()
    commit_put(doc, map, "k", 1)
    assert_receive {:lorax_event, _, %Event{}}
    :erlang.garbage_collect()
    commit_put(doc, map, "k", 2)
    assert_receive {:lorax_event, _, %Event{}}
  end

  test "the subscription ends when the receiving process exits" do
    doc = Doc.new()
    map = Doc.get_map!(doc, "root")
    me = self()

    {pid, mref} =
      spawn_monitor(fn ->
        send(me, {:sub, Events.subscribe!(doc)})
        receive(do: (:stop -> :ok))
      end)

    assert_receive {:sub, sub}
    assert Events.alive?(sub)
    send(pid, :stop)
    assert_receive {:DOWN, ^mref, _, _, _}
    assert eventually(fn -> not Events.alive?(sub) end)
    commit_put(doc, map, "k", 1)
    commit_put(doc, map, "k", 2)
    assert Doc.get_map!(doc, "root") |> Lorax.Map.get("k") == 2
  end

  test "subscribing on behalf of another pid ties the lifetime to that pid" do
    doc = Doc.new()
    pid = spawn(fn -> receive(do: (:stop -> :ok)) end)
    {:ok, sub} = Events.subscribe(doc, pid)
    assert Events.alive?(sub)
    ref = Process.monitor(pid)
    send(pid, :stop)
    assert_receive {:DOWN, ^ref, _, _, _}
    assert eventually(fn -> not Events.alive?(sub) end)
  end

  test "subscribing a dead pid is an error" do
    doc = Doc.new()
    pid = spawn(fn -> :ok end)
    ref = Process.monitor(pid)
    assert_receive {:DOWN, ^ref, _, _, _}
    assert {:error, %Lorax.Error{kind: :invalid_argument}} = Events.subscribe(doc, pid)
  end

  test "unsubscribe is idempotent" do
    doc = Doc.new()
    {:ok, sub} = Events.subscribe(doc)
    assert Events.alive?(sub)
    assert :ok = Events.unsubscribe(sub)
    refute Events.alive?(sub)
    assert :ok = Events.unsubscribe(sub)
  end

  test "ephemeral store subscriptions follow the same lifetime" do
    store = Lorax.EphemeralStore.new(1000)
    {:ok, sub} = Lorax.EphemeralStore.subscribe(store)
    :erlang.garbage_collect()
    :ok = Lorax.EphemeralStore.set(store, "k", 1)
    assert_receive {:lorax_ephemeral, _, _}
    assert :ok = Events.unsubscribe(sub)
    assert :ok = Events.unsubscribe(sub)
    refute Events.alive?(sub)

    pid = spawn(fn -> receive(do: (:stop -> :ok)) end)
    {:ok, other} = Lorax.EphemeralStore.subscribe_local_update(store, pid)
    ref = Process.monitor(pid)
    send(pid, :stop)
    assert_receive {:DOWN, ^ref, _, _, _}
    assert eventually(fn -> not Events.alive?(other) end)
  end

  defp eventually(fun, attempts \\ 100) do
    cond do
      fun.() -> true
      attempts == 0 -> false
      true -> Process.sleep(10) && eventually(fun, attempts - 1)
    end
  end
end
