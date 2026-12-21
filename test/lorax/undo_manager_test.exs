defmodule Lorax.UndoManagerTest do
  use ExUnit.Case, async: true

  alias Lorax.{Doc, UndoManager}

  defp put(doc, map, key, value) do
    :ok = Lorax.Map.put(map, key, value)
    Doc.commit(doc)
  end

  test "undo and redo round trip" do
    doc = Doc.new()
    map = Doc.get_map!(doc, "root")
    undo = UndoManager.new(doc)

    refute UndoManager.can_undo?(undo)
    put(doc, map, "k", 1)
    assert UndoManager.can_undo?(undo)
    assert UndoManager.undo_count(undo) == 1

    assert {:ok, true} = UndoManager.undo(undo)
    assert Lorax.Map.get(map, "k") == nil
    assert UndoManager.can_redo?(undo)
    assert UndoManager.redo_count(undo) == 1

    assert {:ok, true} = UndoManager.redo(undo)
    assert Lorax.Map.get(map, "k") == 1
    refute UndoManager.can_redo?(undo)
  end

  test "undo with an empty stack returns false" do
    undo = UndoManager.new(Doc.new())
    assert {:ok, false} = UndoManager.undo(undo)
    assert UndoManager.redo!(undo) == false
  end

  test "checkpoints and steps" do
    doc = Doc.new()
    map = Doc.get_map!(doc, "root")
    undo = UndoManager.new(doc)
    put(doc, map, "a", 1)
    put(doc, map, "b", 2)
    assert UndoManager.undo_count(undo) == 2
    assert UndoManager.undo!(undo)
    assert Lorax.Map.get(map, "a") == 1
    assert Lorax.Map.get(map, "b") == nil
    assert :ok = UndoManager.record_new_checkpoint(undo)
  end

  test "grouping merges steps" do
    doc = Doc.new()
    map = Doc.get_map!(doc, "root")
    undo = UndoManager.new(doc)
    :ok = UndoManager.group_start(undo)
    put(doc, map, "a", 1)
    put(doc, map, "b", 2)
    :ok = UndoManager.group_end(undo)
    assert UndoManager.undo_count(undo) == 1
    assert {:ok, true} = UndoManager.undo(undo)
    assert Lorax.Map.get(map, "a") == nil
  end

  test "excluded origins are not recorded, and configuration setters work" do
    doc = Doc.new()
    map = Doc.get_map!(doc, "root")
    undo = UndoManager.new(doc)
    assert :ok = UndoManager.add_exclude_origin_prefix(undo, "sys:")
    assert :ok = UndoManager.set_max_undo_steps(undo, 5)
    assert :ok = UndoManager.set_merge_interval(undo, 0)

    :ok = Lorax.Map.put(map, "k", 1)
    Doc.commit(doc, origin: "sys:load")
    refute UndoManager.can_undo?(undo)

    assert :ok = UndoManager.pause(undo)
    assert UndoManager.paused?(undo)
    assert :ok = UndoManager.resume(undo)
    assert :ok = UndoManager.clear(undo)
  end

  test "undo emits events to subscribers" do
    doc = Doc.new()
    map = Doc.get_map!(doc, "root")
    undo = UndoManager.new(doc)
    put(doc, map, "k", 1)
    {:ok, %{id: id} = sub} = Lorax.Events.subscribe(doc)
    {:ok, true} = UndoManager.undo(undo)

    assert_receive {:lorax_event, ^id,
                    %Lorax.Event{events: [%{diff: {:map, %{"k" => :deleted}}}]}}

    assert :ok = Lorax.Events.unsubscribe(sub)
  end
end
