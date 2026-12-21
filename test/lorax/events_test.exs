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

  test "dropping the subscription handle cancels it" do
    doc = Doc.new()
    map = Doc.get_map!(doc, "root")
    me = self()

    spawn(fn ->
      {:ok, _sub} = Events.subscribe(doc, me)
      send(me, :subscribed)
    end)

    assert_receive :subscribed
    :erlang.garbage_collect()
    Process.sleep(50)
    commit_put(doc, map, "k", 1)
    refute_receive {:lorax_event, _, _}, 150
  end
end
