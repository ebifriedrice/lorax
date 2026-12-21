defmodule Lorax.ConfigTest do
  # Changes the application environment, which is global.
  use ExUnit.Case, async: false

  @moduletag :capture_log

  alias Lorax.{Config, Doc, EphemeralStore, UndoManager}

  @keys [
    :memory_budget,
    :doc,
    :undo,
    :ephemeral_timeout,
    :spill,
    :copy_threshold,
    :instance,
    :document,
    :presence
  ]

  setup context do
    saved = for key <- @keys, do: {key, Application.fetch_env(:lorax, key)}

    on_exit(fn ->
      for {key, saved} <- saved do
        case saved do
          {:ok, value} -> Application.put_env(:lorax, key, value)
          :error -> Application.delete_env(:lorax, key)
        end
      end

      if context[:restarts] do
        Application.stop(:lorax)
        {:ok, _} = Application.ensure_all_started(:lorax)
      end
    end)
  end

  describe "the OTP layer sections" do
    test "have documented defaults" do
      config = Config.validate!()

      assert Enum.sort(config[:instance]) ==
               [scope: nil, start_scope: true, storage: {Lorax.Storage.Memory, []}]

      assert Map.new(config[:document]) == %{
               idle_timeout: 600_000,
               compact_every: 500,
               durability: :buffered,
               sync_interval: 30_000,
               cluster: true,
               hibernate_after: 15_000
             }

      assert Enum.sort(config[:presence]) == [sweep_interval: 5_000, timeout: nil]
    end

    test "are validated" do
      Application.put_env(:lorax, :document, compact_every: 0)
      assert_raise ArgumentError, ~r/compact_every/, &Config.validate!/0

      Application.put_env(:lorax, :document, durability: :maybe)
      assert_raise ArgumentError, ~r/durability/, &Config.validate!/0

      Application.put_env(:lorax, :instance, storage: Lorax.Storage.Memory)
      assert_raise ArgumentError, ~r/storage/, &Config.validate!/0
    end

    test "configuration reaches the documents and presence of an instance" do
      Application.put_env(:lorax, :document, compact_every: 3, idle_timeout: :infinity)
      Application.put_env(:lorax, :presence, timeout: 777)
      name = Lorax.TestHelpers.unique_name()
      start_supervised!({Lorax, name: name})

      {:ok, doc} = Lorax.open(name, "d")
      assert %{compact_every: 3, idle_timeout: :infinity} = :sys.get_state(doc).settings

      {:ok, room} = Lorax.Presence.open(name, "r")
      assert :sys.get_state(room).timeout == 777
    end

    test "the configured storage is the default of an instance" do
      dir = Lorax.TestHelpers.tmp_dir()
      Application.put_env(:lorax, :instance, storage: {Lorax.Storage.File, dir: dir})
      name = Lorax.TestHelpers.unique_name()
      start_supervised!({Lorax, name: name})
      {:ok, doc} = Lorax.open(name, "d")
      Lorax.TestHelpers.append(doc, "t", "x")
      assert [_ | _] = File.ls!(dir)
    end
  end

  describe "validate!/0" do
    test "fills in every default" do
      assert %{} = config = Map.new(Config.validate!())
      assert config.copy_threshold == 64
      assert config.ephemeral_timeout == 30_000
      assert config.memory_budget == nil

      assert Enum.sort(config.spill) ==
               [check_errors: :after_write, clean_orphans_on_start: true, log_errors: true]

      assert Enum.sort(config.doc) == [change_merge_interval: nil, record_timestamp: nil]
      assert Enum.sort(config.undo) == [max_undo_steps: nil, merge_interval: nil]
    end

    test "accepts a full configuration" do
      Application.put_env(:lorax, :memory_budget, max_doc_bytes: 1_000_000, spill_dir: "/tmp/x")
      Application.put_env(:lorax, :spill, check_errors: false)
      assert Config.validate!()[:memory_budget][:max_doc_bytes] == 1_000_000
      assert Config.validate!()[:spill][:check_errors] == false
    end

    test "names the offending key" do
      Application.put_env(:lorax, :copy_threshold, -1)
      assert_raise ArgumentError, ~r/:copy_threshold/, &Config.validate!/0

      Application.put_env(:lorax, :copy_threshold, 64)
      Application.put_env(:lorax, :memory_budget, max_doc_bytes: "big")
      assert_raise ArgumentError, ~r/:max_doc_bytes/, &Config.validate!/0

      Application.put_env(:lorax, :memory_budget, nil)
      Application.put_env(:lorax, :spill, check_errors: :sometimes)
      assert_raise ArgumentError, ~r/:check_errors/, &Config.validate!/0
    end

    test "rejects unknown nested keys" do
      Application.put_env(:lorax, :undo, max_steps: 3)
      assert_raise ArgumentError, ~r/max_steps/, &Config.validate!/0
    end

    @tag :restarts
    test "the application refuses to start with an invalid configuration" do
      Application.stop(:lorax)
      Application.put_env(:lorax, :ephemeral_timeout, :soon)
      assert {:error, _} = Application.ensure_all_started(:lorax)
    end
  end

  describe "memory budget precedence" do
    test "the configured budget applies to new documents" do
      Application.put_env(:lorax, :memory_budget, max_doc_bytes: 5_000_000)
      assert Doc.memory_budget(Doc.new()) == [max_doc_bytes: 5_000_000]
    end

    test "a per-call budget merges over the configured one, key by key" do
      Application.put_env(:lorax, :memory_budget, max_doc_bytes: 5_000_000, max_undo_bytes: 10)
      doc = Doc.new(memory_budget: [max_doc_bytes: 7_000_000, max_pending_bytes: 20])

      assert Enum.sort(Doc.memory_budget(doc)) ==
               [max_doc_bytes: 7_000_000, max_pending_bytes: 20, max_undo_bytes: 10]
    end

    test "nil opts out of the configured budget" do
      Application.put_env(:lorax, :memory_budget, max_doc_bytes: 5_000_000)
      assert Doc.memory_budget(Doc.new(memory_budget: nil)) == []
    end

    test "a nil key drops that key" do
      Application.put_env(:lorax, :memory_budget, max_doc_bytes: 5_000_000, max_undo_bytes: 10)
      doc = Doc.new(memory_budget: [max_undo_bytes: nil])
      assert Doc.memory_budget(doc) == [max_doc_bytes: 5_000_000]
    end

    test "invalid per-call budgets raise" do
      assert_raise ArgumentError, ~r/bogus/, fn -> Doc.new(memory_budget: [bogus: 1]) end
      assert_raise ArgumentError, fn -> Doc.new(memory_budget: [max_doc_bytes: -1]) end
      assert_raise ArgumentError, fn -> Doc.new(unknown: 1) end
    end

    test "from_snapshot applies the budget" do
      snapshot = Doc.export!(Doc.new())
      Application.put_env(:lorax, :memory_budget, max_doc_bytes: 5_000_000)
      assert {:ok, doc} = Doc.from_snapshot(snapshot)
      assert Doc.memory_budget(doc) == [max_doc_bytes: 5_000_000]

      assert {:ok, doc} = Doc.from_snapshot(snapshot, memory_budget: nil)
      assert Doc.memory_budget(doc) == []
    end

    test "the import limit of the budget applies to a restore" do
      snapshot = Doc.export!(seeded(Doc.new()))

      assert {:error, %Lorax.Error{kind: :memory_limit_exceeded}} =
               Doc.from_snapshot(snapshot, memory_budget: [max_import_blob_bytes: 8])
    end

    test "a fork inherits the budget of its source" do
      source = Doc.new(memory_budget: [max_doc_bytes: 3_000_000])
      Application.put_env(:lorax, :memory_budget, max_doc_bytes: 5_000_000)

      assert Doc.memory_budget(Doc.fork(source)) == [max_doc_bytes: 3_000_000]
      assert {:ok, forked} = Doc.fork_at(source, [])
      assert Doc.memory_budget(forked) == [max_doc_bytes: 3_000_000]
    end

    test "a fork of an unbounded document gets the configured budget" do
      source = Doc.new()
      Application.put_env(:lorax, :memory_budget, max_doc_bytes: 5_000_000)

      assert Doc.memory_budget(Doc.fork(source)) == [max_doc_bytes: 5_000_000]

      assert Doc.memory_budget(Doc.fork(source, memory_budget: [max_doc_bytes: 9])) == [
               max_doc_bytes: 9
             ]

      assert Doc.memory_budget(Doc.fork(source, memory_budget: nil)) == []
    end
  end

  describe "document settings" do
    test "record_timestamp comes from the configuration unless overridden" do
      Application.put_env(:lorax, :doc, record_timestamp: true)

      assert committed_timestamp(Doc.new()) > 0
      assert committed_timestamp(Doc.new(record_timestamp: false)) == 0
    end

    test "change_merge_interval comes from the configuration" do
      Application.put_env(:lorax, :doc, change_merge_interval: 1000)
      doc = Doc.new(peer_id: 1, record_timestamp: true)
      map = Doc.get_map!(doc, "m")
      Lorax.Map.put!(map, "a", 1)
      Doc.commit(doc)
      Lorax.Map.put!(map, "b", 2)
      Doc.commit(doc)
      assert Doc.len_changes(doc) == 1

      doc = Doc.new(peer_id: 2, record_timestamp: true, change_merge_interval: 0)
      map = Doc.get_map!(doc, "m")
      Lorax.Map.put!(map, "a", 1)
      Doc.commit(doc)
      Process.sleep(1100)
      Lorax.Map.put!(map, "b", 2)
      Doc.commit(doc)
      assert Doc.len_changes(doc) == 2
    end
  end

  describe "undo manager" do
    test "max_undo_steps and merge_interval come from the configuration" do
      Application.put_env(:lorax, :undo, max_undo_steps: 2)
      undo = undo_after_edits(5)
      assert UndoManager.undo_count(undo) == 2
    end

    test "options override the configuration" do
      Application.put_env(:lorax, :undo, max_undo_steps: 2)
      assert UndoManager.undo_count(undo_after_edits(5, max_undo_steps: 4)) == 4
    end

    test "merge_interval merges consecutive commits" do
      Application.put_env(:lorax, :undo, merge_interval: 60_000)
      assert UndoManager.undo_count(undo_after_edits(5)) == 1
      assert UndoManager.undo_count(undo_after_edits(5, merge_interval: 0)) == 5
    end

    test "defaults stay Loro's when nothing is configured" do
      assert UndoManager.undo_count(undo_after_edits(5)) == 5
    end
  end

  describe "ephemeral stores" do
    test "new/0 uses the configured timeout" do
      Application.put_env(:lorax, :ephemeral_timeout, 50)
      store = EphemeralStore.new()
      :ok = EphemeralStore.set(store, "k", 1)
      assert EphemeralStore.get(store, "k") == 1
      Process.sleep(120)
      :ok = EphemeralStore.remove_outdated(store)
      assert EphemeralStore.get(store, "k") == nil
    end

    test "new/0 defaults to 30 seconds" do
      store = EphemeralStore.new()
      :ok = EphemeralStore.set(store, "k", 1)
      Process.sleep(60)
      :ok = EphemeralStore.remove_outdated(store)
      assert EphemeralStore.get(store, "k") == 1
    end
  end

  describe "copy threshold" do
    @tag :restarts
    test "is applied when the application starts" do
      doc = seeded(Doc.new())
      assert :binary.referenced_byte_size(Doc.export!(doc)) < byte_size(Doc.export!(doc))

      restart_with(copy_threshold: 1_000_000)
      export = Doc.export!(doc)
      assert byte_size(export) > 64
      assert :binary.referenced_byte_size(export) == byte_size(export)

      restart_with(copy_threshold: 0)
      export = Doc.export!(doc)
      assert :binary.referenced_byte_size(export) < byte_size(export)
    end
  end

  defp restart_with(config) do
    Application.stop(:lorax)
    for {key, value} <- config, do: Application.put_env(:lorax, key, value)
    {:ok, _} = Application.ensure_all_started(:lorax)
  end

  defp seeded(doc) do
    Lorax.Text.insert!(Doc.get_text!(doc, "t"), 0, String.duplicate("hello ", 40))
    Doc.commit(doc)
    doc
  end

  defp committed_timestamp(doc) do
    Lorax.Map.put!(Doc.get_map!(doc, "m"), "k", 1)
    Doc.commit(doc)
    {peer, counter} = hd(Doc.oplog_frontiers(doc))
    Doc.get_change!(doc, {peer, counter}).timestamp
  end

  defp undo_after_edits(count, opts \\ []) do
    doc = Doc.new(peer_id: 1)
    undo = UndoManager.new(doc, opts)
    map = Doc.get_map!(doc, "m")

    for i <- 1..count do
      Lorax.Map.put!(map, "k#{i}", i)
      Doc.commit(doc)
    end

    undo
  end
end
