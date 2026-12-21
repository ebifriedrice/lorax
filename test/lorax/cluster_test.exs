defmodule Lorax.ClusterTest do
  use ExUnit.Case, async: true

  import Lorax.TestHelpers

  alias Lorax.Document

  # Two instances that share a :pg scope stand in for two nodes.
  setup do
    scope = unique_name("Lorax.TestScope")
    a = unique_name("Lorax.TestA")
    b = unique_name("Lorax.TestB")
    start_supervised!(Supervisor.child_spec({Lorax, name: a, scope: scope}, id: :a))
    start_supervised!(Supervisor.child_spec({Lorax, name: b, scope: scope}, id: :b))
    {:ok, a: a, b: b, scope: scope}
  end

  test "an edit in one instance reaches the other, in both directions", %{a: a, b: b} do
    {:ok, da} = Lorax.open(a, "doc")
    {:ok, db} = Lorax.open(b, "doc")
    Document.subscribe(da)
    Document.subscribe(db)

    append(da, "t", "from a")
    assert_receive {:lorax, "doc", %Lorax.Event{by: :local}}
    assert_receive {:lorax, "doc", %Lorax.Event{by: :import}}
    assert text(db, "t") == "from a"

    append(db, "u", "from b")
    assert_receive {:lorax, "doc", %Lorax.Event{by: :local}}
    assert_receive {:lorax, "doc", %Lorax.Event{by: :import}}
    assert Document.value(da) == %{"t" => "from a", "u" => "from b"}
    assert Document.value(da) == Document.value(db)
  end

  test "remote updates are persisted but not sent on again", %{a: a, b: b} do
    {:ok, da} = Lorax.open(a, "doc")
    {:ok, db} = Lorax.open(b, "doc")
    append(da, "t", "x")
    eventually(fn -> Document.stats(db).last_seq == 1 end)
    assert Document.stats(da).last_seq == 1

    {mod, state} = Lorax.Instance.fetch!(b).storage
    assert {:ok, %{updates: [_]}} = mod.load(state, "doc")
  end

  test "documents with other ids do not interfere", %{a: a, b: b} do
    {:ok, x} = Lorax.open(a, "x")
    {:ok, y} = Lorax.open(b, "y")
    append(x, "t", "x")
    assert Document.value(y) == %{}
    assert Document.stats(x).peers == 0
  end

  test "a late joiner catches up and so does the older copy", %{a: a, b: b} do
    {:ok, da} = Lorax.open(a, "doc")
    append(da, "t", "early")

    {:ok, db} = Lorax.open(b, "doc")
    eventually(fn -> Document.value(db) == %{"t" => "early"} end)

    # Divergent history that existed before the two met: one copy was offline.
    :ok = Lorax.close(b, "doc")
    {:ok, offline} = Lorax.open(b, "doc", cluster: false)
    append(offline, "off", "while offline")
    :ok = Lorax.close(b, "doc")
    append(da, "t", " and more")

    {:ok, db} = Lorax.open(b, "doc")
    expected = %{"t" => "early and more", "off" => "while offline"}
    eventually(fn -> Document.value(db) == expected end)
    eventually(fn -> Document.value(da) == expected end)
  end

  test "a version announcement heals a missed message", %{a: a, b: b} do
    {:ok, da} = Lorax.open(a, "doc", cluster: false, sync_interval: :infinity)
    {:ok, db} = Lorax.open(b, "doc", sync_interval: :infinity)
    append(da, "t", "never broadcast")
    assert Document.value(db) == %{}

    send(da, {:lorax_sync, :vv, "doc", db, Document.version(db)})
    eventually(fn -> Document.value(db) == %{"t" => "never broadcast"} end)

    # And the other way round: the announcer is behind, the receiver asks back.
    append(db, "u", "b only")
    send(db, {:lorax_sync, :vv, "doc", da, Document.version(da)})
    eventually(fn -> Document.value(da) == Document.value(db) end)
  end

  test "a copy that left the group and rejoined catches up", %{a: a, b: b, scope: scope} do
    {:ok, da} = Lorax.open(a, "doc")
    {:ok, db} = Lorax.open(b, "doc")
    group = {:lorax_doc, "doc"}

    :ok = :pg.leave(scope, group, db)
    eventually(fn -> Document.stats(da).peers == 0 end)
    append(da, "t", "while apart")
    assert Document.value(db) == %{}

    :ok = :pg.join(scope, group, db)
    eventually(fn -> Document.value(db) == %{"t" => "while apart"} end)
  end

  test "periodic anti-entropy runs and is harmless when copies agree", %{a: a, b: b} do
    {:ok, da} = Lorax.open(a, "doc", sync_interval: 10)
    {:ok, db} = Lorax.open(b, "doc", sync_interval: 10)
    append(da, "t", "x")
    eventually(fn -> Document.value(db) == %{"t" => "x"} end)
    send(da, :anti_entropy)
    assert Document.stats(da).last_seq == 1
    assert Document.stats(db).last_seq == 1
    assert :sys.get_state(da).anti_entropy_timer
  end

  test "an update with missing dependencies is held and completed later", %{a: a, b: b} do
    {:ok, da} = Lorax.open(a, "doc", peer_id: 1, sync_interval: :infinity)
    {:ok, db} = Lorax.open(b, "doc", cluster: false, sync_interval: :infinity)
    append(da, "t", "one")
    {:ok, first} = Document.export(da, {:updates, %{}})
    v1 = Document.version(da)
    append(da, "t", " two")
    {:ok, all} = Document.export(da, {:updates, %{}})
    {:ok, second_only} = Document.export(da, {:updates, v1})

    assert {:ok, %{pending: pending}} = Document.apply_update(db, second_only)
    assert pending != nil
    refute Document.value(db)["t"] in ["one", "one two"]
    assert {:ok, _} = Document.apply_update(db, first)
    assert Document.value(db) == %{"t" => "one two"}
    assert {:ok, _} = Document.apply_update(db, all)
  end

  test "cluster: false keeps a document to itself", %{a: a, b: b} do
    {:ok, da} = Lorax.open(a, "doc", cluster: false)
    {:ok, db} = Lorax.open(b, "doc")
    append(da, "t", "private")
    refute_receive _, 50
    assert Document.value(db) == %{}
  end

  test "the telemetry event for received updates", %{a: a, b: b} do
    id = {__MODULE__, make_ref()}
    parent = self()

    :telemetry.attach(
      id,
      [:lorax, :sync, :update_received],
      &__MODULE__.forward/4,
      parent
    )

    on_exit(fn -> :telemetry.detach(id) end)

    {:ok, da} = Lorax.open(a, "doc")
    {:ok, _db} = Lorax.open(b, "doc")
    append(da, "t", "x")
    assert_receive {:sync, %{bytes: bytes}, %{doc_id: "doc", instance: ^b}} when bytes > 0
  end

  def forward(_event, measurements, metadata, parent),
    do: send(parent, {:sync, measurements, metadata})
end
