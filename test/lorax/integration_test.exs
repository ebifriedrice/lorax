defmodule Lorax.IntegrationTest do
  use ExUnit.Case, async: true

  alias Lorax.{Doc, Events, EphemeralStore, UndoManager}

  defp subscribed(name_fun) do
    doc = Doc.new()
    container = name_fun.(doc)
    {:ok, sub} = Events.subscribe(doc)
    # Subscriptions are cancelled when garbage collected, so root it in the process dictionary.
    Process.put({:lorax_test_subscription, sub.id}, sub)
    {doc, container, sub.id}
  end

  defp sync(from, to) do
    :ok = Doc.commit(from)
    {:ok, _status} = Doc.import(to, Doc.export!(from, :updates))
    :ok
  end

  describe "event diffs" do
    test "text insert, attributes and marks" do
      {doc, text, id} = subscribed(&Doc.get_text!(&1, "t"))

      :ok = Lorax.Text.insert(text, 0, "hello")
      :ok = Doc.commit(doc)

      assert_receive {:lorax_event, ^id,
                      %{events: [%{diff: {:text, [%{insert: "hello"} = item]}}]}}

      refute Map.has_key?(item, :attributes)

      :ok = Lorax.Text.mark(text, 0, 5, "bold", true)
      :ok = Doc.commit(doc)

      assert_receive {:lorax_event, ^id, %{events: [%{diff: {:text, items}}]}}
      assert %{retain: 5, attributes: %{"bold" => true}} in items
    end

    test "list insert and delete" do
      {doc, list, id} = subscribed(&Doc.get_list!(&1, "l"))

      :ok = Lorax.List.push(list, 1)
      :ok = Lorax.List.push(list, 2)
      :ok = Doc.commit(doc)
      assert_receive {:lorax_event, ^id, %{events: [%{diff: {:list, [%{insert: [1, 2]}]}}]}}

      :ok = Lorax.List.delete(list, 0, 1)
      :ok = Doc.commit(doc)
      assert_receive {:lorax_event, ^id, %{events: [%{diff: {:list, [%{delete: 1}]}}]}}
    end

    test "map delete reports :deleted" do
      {doc, map, id} = subscribed(&Doc.get_map!(&1, "m"))

      :ok = Lorax.Map.put(map, "k", 1)
      :ok = Doc.commit(doc)
      assert_receive {:lorax_event, ^id, %{events: [%{diff: {:map, %{"k" => 1}}}]}}

      :ok = Lorax.Map.delete(map, "k")
      :ok = Doc.commit(doc)
      assert_receive {:lorax_event, ^id, %{events: [%{diff: {:map, %{"k" => :deleted}}}]}}
    end

    test "tree create and move" do
      {doc, tree, id} = subscribed(&Doc.get_tree!(&1, "tr"))

      {:ok, a} = Lorax.Tree.create(tree, nil)
      {:ok, b} = Lorax.Tree.create(tree, nil)
      :ok = Doc.commit(doc)

      assert_receive {:lorax_event, ^id, %{events: [%{diff: {:tree, items}}]}}
      assert [%{action: :create, target: ^a, parent: nil}, %{action: :create, target: ^b}] = items
      assert Enum.all?(items, &is_binary(&1.position))

      :ok = Lorax.Tree.move(tree, b, a)
      :ok = Doc.commit(doc)

      assert_receive {:lorax_event, ^id, %{events: [%{diff: {:tree, [move]}}]}}
      assert %{action: :move, target: ^b, parent: ^a, old_parent: nil} = move
    end

    test "counter" do
      {doc, counter, id} = subscribed(&Doc.get_counter!(&1, "c"))

      :ok = Lorax.Counter.increment(counter, 3)
      :ok = Doc.commit(doc)

      assert_receive {:lorax_event, ^id, %{events: [%{diff: {:counter, 3.0}}]}}
    end

    test "Doc.diff output round-trips through apply_diff" do
      doc = Doc.new()
      map = Doc.get_map!(doc, "m")
      text = Doc.get_text!(doc, "t")
      tree = Doc.get_tree!(doc, "tr")
      :ok = Lorax.Map.put(map, "k", "v")
      :ok = Lorax.Text.insert(text, 0, "abc")
      {:ok, _} = Lorax.Tree.create(tree, nil)
      :ok = Doc.commit(doc)

      diff = Doc.diff!(doc, [], Doc.oplog_frontiers(doc))
      other = Doc.new()
      :ok = Doc.apply_diff(other, diff)

      assert Doc.get_deep_value(other) |> Map.take(["m", "t"]) ==
               Doc.get_deep_value(doc) |> Map.take(["m", "t"])
    end
  end

  describe "cursors" do
    test "text cursor follows concurrent inserts from another doc" do
      a = Doc.new()
      ta = Doc.get_text!(a, "t")
      :ok = Lorax.Text.insert(ta, 0, "hello world")
      :ok = Doc.commit(a)

      b = Doc.new()
      :ok = sync(a, b)
      tb = Doc.get_text!(b, "t")

      cursor = Lorax.Text.get_cursor(ta, 6)
      assert %Lorax.Cursor{} = cursor

      :ok = Lorax.Text.insert(tb, 0, ">>> ")
      :ok = sync(b, a)

      assert Lorax.Text.to_string(ta) == ">>> hello world"
      assert %{pos: 10} = Doc.cursor_pos!(a, cursor)
    end

    test "list cursor follows concurrent inserts from another doc" do
      a = Doc.new()
      la = Doc.get_list!(a, "l")
      for v <- [:a, :b, :c], do: :ok = Lorax.List.push(la, Atom.to_string(v))
      :ok = Doc.commit(a)

      b = Doc.new()
      :ok = sync(a, b)
      lb = Doc.get_list!(b, "l")

      cursor = Lorax.List.get_cursor(la, 2)
      assert %Lorax.Cursor{} = cursor

      :ok = Lorax.List.insert(lb, 0, "x")
      :ok = Lorax.List.insert(lb, 0, "y")
      :ok = sync(b, a)

      assert %{pos: 4} = Doc.cursor_pos!(a, cursor)
    end
  end

  test "undo restores text" do
    doc = Doc.new()
    text = Doc.get_text!(doc, "t")
    undo = UndoManager.new(doc)

    :ok = Lorax.Text.insert(text, 0, "hello")
    :ok = Doc.commit(doc)
    assert {:ok, true} = UndoManager.undo(undo)
    assert Lorax.Text.to_string(text) == ""
    assert {:ok, true} = UndoManager.redo(undo)
    assert Lorax.Text.to_string(text) == "hello"
  end

  test "jsonpath subscription fires on matching changes" do
    doc = Doc.new()
    map = Doc.get_map!(doc, "m")
    {:ok, sub} = Events.subscribe_jsonpath(doc, "$.m.k")
    id = sub.id

    :ok = Lorax.Map.put(map, "k", 1)
    :ok = Doc.commit(doc)

    assert_receive {:lorax_jsonpath, ^id}
    assert :ok = Events.unsubscribe(sub)
  end

  describe "ephemeral store subscriptions" do
    test "fires on set" do
      store = EphemeralStore.new(30_000)
      {:ok, %{id: id} = sub} = EphemeralStore.subscribe(store)

      :ok = EphemeralStore.set(store, "cursor", %{"x" => 1})

      assert_receive {:lorax_ephemeral, ^id,
                      %{by: :local, added: ["cursor"], updated: [], removed: []}}

      :ok = EphemeralStore.set(store, "cursor", %{"x" => 2})
      assert_receive {:lorax_ephemeral, ^id, %{by: :local, updated: ["cursor"]}}

      :ok = EphemeralStore.delete(store, "cursor")
      assert_receive {:lorax_ephemeral, ^id, %{removed: ["cursor"]}}

      assert :ok = Events.unsubscribe(sub)
    end

    test "fires on apply and replicates through local updates" do
      a = EphemeralStore.new(30_000)
      b = EphemeralStore.new(30_000)
      {:ok, %{id: update_id} = update_sub} = EphemeralStore.subscribe_local_update(a)
      {:ok, %{id: id} = sub} = EphemeralStore.subscribe(b)

      :ok = EphemeralStore.set(a, "user", "ada")
      assert_receive {:lorax_ephemeral_update, ^update_id, bytes} when is_binary(bytes)

      :ok = EphemeralStore.apply(b, bytes)
      assert_receive {:lorax_ephemeral, ^id, %{by: :import, added: ["user"]}}
      assert EphemeralStore.get(b, "user") == "ada"

      assert :ok = Events.unsubscribe(update_sub)
      assert :ok = Events.unsubscribe(sub)
    end
  end
end
