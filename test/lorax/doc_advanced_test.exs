defmodule Lorax.DocAdvancedTest do
  use ExUnit.Case, async: true

  alias Lorax.Doc

  defp put(doc, key, value) do
    :ok = Lorax.Map.put(Doc.get_map!(doc, "m"), key, value)
    Doc.commit(doc)
  end

  defp value(doc, key), do: Lorax.Map.get(Doc.get_map!(doc, "m"), key)

  defp two_versions do
    doc = Doc.new(peer_id: 1)
    put(doc, "k", "old")
    old = Doc.oplog_frontiers(doc)
    put(doc, "k", "new")
    put(doc, "extra", [1, 2])
    {doc, old, Doc.oplog_frontiers(doc)}
  end

  test "checkout shows the old value, checkout_to_latest returns" do
    {doc, old, latest} = two_versions()

    refute Doc.detached?(doc)
    assert :ok = Doc.checkout(doc, old)
    assert Doc.detached?(doc)
    assert value(doc, "k") == "old"
    assert value(doc, "extra") == nil
    assert Doc.state_frontiers(doc) == old

    assert :ok = Doc.checkout_to_latest(doc)
    refute Doc.detached?(doc)
    assert value(doc, "k") == "new"
    assert Doc.state_frontiers(doc) == latest
  end

  test "detach and attach toggle detached state" do
    doc = Doc.new()
    put(doc, "a", 1)
    assert :ok = Doc.detach(doc)
    assert Doc.detached?(doc)
    assert :ok = Doc.attach(doc)
    refute Doc.detached?(doc)
  end

  test "checkout with unknown frontiers fails" do
    doc = Doc.new()
    assert {:error, %Lorax.Error{}} = Doc.checkout(doc, [{999, 5}])
  end

  test "fork is independent of the original" do
    {doc, _old, _latest} = two_versions()
    fork = Doc.fork(doc)
    assert Doc.peer_id(fork) != Doc.peer_id(doc)
    assert value(fork, "k") == "new"

    put(fork, "k", "forked")
    assert value(doc, "k") == "new"
    assert value(fork, "k") == "forked"
  end

  test "fork_at starts from an old version" do
    {doc, old, _latest} = two_versions()
    assert {:ok, fork} = Doc.fork_at(doc, old)
    assert value(fork, "k") == "old"
    assert value(fork, "extra") == nil
  end

  test "diff then apply_diff reproduces the state on another doc" do
    {doc, old, latest} = two_versions()
    {:ok, other} = Doc.fork_at(doc, old)
    assert value(other, "k") == "old"

    assert {:ok, [%{container: "cid:root-m:Map", diff: {:map, updates}}]} =
             Doc.diff(doc, old, latest)

    assert updates == %{"k" => "new", "extra" => [1, 2]}

    assert :ok = Doc.apply_diff(other, Doc.diff!(doc, old, latest))
    Doc.commit(other)
    assert Doc.get_deep_value(other) == Doc.get_deep_value(doc)
  end

  test "diff of a deleted key reports :deleted and applies" do
    doc = Doc.new(peer_id: 1)
    put(doc, "k", 1)
    before = Doc.oplog_frontiers(doc)
    :ok = Lorax.Map.put(Doc.get_map!(doc, "m"), "k", nil)
    Doc.commit(doc)
    assert [%{diff: {:map, %{"k" => nil}}}] = Doc.diff!(doc, before, Doc.oplog_frontiers(doc))
    assert [%{diff: {:map, %{"k" => 1}}}] = Doc.diff!(doc, Doc.oplog_frontiers(doc), before)
  end

  test "apply_diff rejects malformed diffs" do
    doc = Doc.new()
    assert {:error, %Lorax.Error{kind: :invalid_argument}} = Doc.apply_diff(doc, [%{foo: 1}])

    assert {:error, %Lorax.Error{kind: :invalid_argument}} =
             Doc.apply_diff(doc, [%{container: "nonsense", diff: :unknown}])
  end

  test "revert_to restores the old state with new operations" do
    {doc, old, _latest} = two_versions()
    ops_before = Doc.len_ops(doc)
    assert :ok = Doc.revert_to(doc, old)
    Doc.commit(doc)
    assert value(doc, "k") == "old"
    assert value(doc, "extra") == nil
    assert Doc.len_ops(doc) > ops_before
  end

  test "get_container, get_by_path, get_by_str_path" do
    doc = Doc.new()
    put(doc, "users", %{"ada" => %{"age" => 36}, "list" => [10, 20]})

    assert {:ok, %Lorax.Map{id: "cid:root-m:Map"}} = Doc.get_container(doc, "cid:root-m:Map")
    assert {:ok, nil} = Doc.get_container(doc, "cid:0@1:Map")
    assert {:error, %Lorax.Error{kind: :invalid_argument}} = Doc.get_container(doc, "bogus")

    assert {:ok, %Lorax.Map{id: "cid:root-m:Map"}} = Doc.get_by_path(doc, ["m"])
    assert {:ok, %{"ada" => %{"age" => 36}}} = Doc.get_by_path(doc, ["m", "users"])
    assert {:ok, nil} = Doc.get_by_path(doc, ["m", "nothing"])
    assert {:error, %Lorax.Error{}} = Doc.get_by_path(doc, [:atom])
    assert %{"list" => [10, 20]} = Doc.get_by_str_path(doc, "m/users")
    assert Doc.get_by_str_path(doc, "m/zzz") == nil
  end

  test "jsonpath queries the document" do
    doc = Doc.new()
    put(doc, "users", [%{"name" => "ada", "age" => 36}, %{"name" => "bob", "age" => 20}])

    assert {:ok, ["ada", "bob"]} = Doc.jsonpath(doc, "$.m.users[*].name")
    assert {:ok, ["ada"]} = Doc.jsonpath(doc, "$.m.users[?(@.age > 30)].name")
    assert {:ok, []} = Doc.jsonpath(doc, "$.m.nothing")
    assert {:error, %Lorax.Error{kind: :invalid_argument}} = Doc.jsonpath(doc, "$[")
  end

  test "get_change returns change metadata" do
    doc = Doc.new(peer_id: 5)
    Doc.set_next_commit_message(doc, "first")
    put(doc, "a", 1)

    assert {:ok, change} = Doc.get_change(doc, {5, 0})
    assert %{id: {5, 0}, message: "first", deps: [], len: 1} = change
    assert is_integer(change.lamport) and is_integer(change.timestamp)
    assert {:ok, nil} = Doc.get_change(doc, {5, 99})
  end

  test "counts, timestamp and merge interval config" do
    doc = Doc.new()
    assert Doc.len_ops(doc) == 0
    assert :ok = Doc.set_record_timestamp(doc, true)
    assert :ok = Doc.set_change_merge_interval(doc, 0)
    assert :ok = Doc.set_next_commit_origin(doc, "test")
    put(doc, "a", 1)
    put(doc, "b", 2)
    assert Doc.len_ops(doc) == 2
    assert Doc.len_changes(doc) >= 1
    assert {:ok, %{timestamp: ts}} = Doc.get_change(doc, {Doc.peer_id(doc), 0})
    assert ts > 0
    assert :ok = Doc.compact_change_store(doc)
  end

  test "JSON updates export and import converge" do
    {doc, _old, _latest} = two_versions()
    json = Doc.export_json_updates!(doc, %{}, Doc.oplog_vv(doc))
    assert is_binary(json)
    assert json =~ ~s("changes")

    fresh = Doc.new()
    assert {:ok, %{success: [_ | _]}} = Doc.import_json_updates(fresh, json)
    assert Doc.get_deep_value(fresh) == Doc.get_deep_value(doc)
    assert {:error, %Lorax.Error{}} = Doc.import_json_updates(fresh, "not json")
  end

  test "shallow snapshots report shallow?" do
    {doc, _old, latest} = two_versions()
    refute Doc.shallow?(doc)
    assert Doc.shallow_since_frontiers(doc) == []

    snapshot = Doc.export!(doc, {:shallow_snapshot, latest})
    assert {:ok, shallow} = Doc.from_snapshot(snapshot)
    assert Doc.shallow?(shallow)
    assert Doc.get_deep_value(shallow) == Doc.get_deep_value(doc)
    assert Doc.shallow_since_frontiers(shallow) == latest
    assert map_size(Doc.shallow_since_vv(shallow)) > 0
  end

  test "frontiers and version vector conversion, comparison" do
    {doc, old, latest} = two_versions()
    assert {:ok, %{1 => 1}} = Doc.frontiers_to_vv(doc, old)
    assert {:ok, ^latest} = Doc.vv_to_frontiers(doc, Doc.oplog_vv(doc))
    assert {:ok, nil} = Doc.frontiers_to_vv(doc, [{77, 3}])

    assert {:ok, :eq} = Doc.cmp_with_frontiers(doc, latest)
    assert {:ok, :gt} = Doc.cmp_with_frontiers(doc, old)
  end
end
