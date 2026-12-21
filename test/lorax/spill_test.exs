defmodule Lorax.SpillTest do
  # Uses the application environment, the telemetry registry and the file system.
  use ExUnit.Case, async: false

  alias Lorax.{Doc, Spill}

  @moduletag :capture_log

  @budget [
    max_doc_bytes: 400_000,
    high_watermark_bytes: 100_000,
    target_watermark_bytes: 50_000
  ]

  setup do
    dir = Path.join(System.tmp_dir!(), "lorax-spill-test-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    on_exit(fn ->
      File.chmod(dir, 0o700)
      File.rm_rf!(dir)
    end)

    {:ok, dir: dir}
  end

  describe "memory statistics and budgets" do
    test "memory_stats/1 reports every field as a non-negative integer" do
      doc = fill(Doc.new(), 5)
      stats = Doc.memory_stats(doc)

      assert Map.keys(stats) |> Enum.sort() ==
               ~w(arena_bytes block_cache_bytes change_cache_bytes dag_bytes diff_calc_bytes
                  history_cache_bytes kv_bytes pending_bytes spilled_disk_bytes state_bytes
                  total_bytes uncommitted_txn_bytes undo_bytes value_cache_bytes)a

      assert Enum.all?(stats, fn {_key, value} -> is_integer(value) and value >= 0 end)
      assert stats.total_bytes > 0
      assert stats.spilled_disk_bytes == 0
    end

    test "set_memory_budget/2 round-trips and [] clears the limits" do
      doc = Doc.new()
      assert Doc.memory_budget(doc) == []
      assert :ok = Doc.set_memory_budget(doc, max_doc_bytes: 1_000_000, max_undo_bytes: 5)
      assert Enum.sort(Doc.memory_budget(doc)) == [max_doc_bytes: 1_000_000, max_undo_bytes: 5]
      assert :ok = Doc.set_memory_budget(doc, [])
      assert Doc.memory_budget(doc) == []
    end

    test "an unusable spill directory is an error and leaves the document unchanged" do
      doc = Doc.new()

      assert {:error, %Lorax.Error{}} =
               Doc.set_memory_budget(doc, @budget ++ [spill_dir: "/proc/lorax-nope/spill"])

      assert Doc.memory_budget(doc) == []

      assert_raise Lorax.Error, fn ->
        Doc.set_memory_budget!(doc, spill_dir: "/proc/lorax-nope")
      end
    end

    test "reclaim_to_budget/1 fails with :memory_limit_exceeded when the document cannot fit" do
      doc = fill(Doc.new(), 40)
      :ok = Doc.set_memory_budget(doc, max_doc_bytes: 1_000)

      assert {:error, %Lorax.Error{kind: :memory_limit_exceeded, message: message}} =
               Doc.reclaim_to_budget(doc)

      assert message =~ "limit"
      assert_raise Lorax.Error, fn -> Doc.reclaim_to_budget!(doc) end
    end

    test "reclaim_to_budget/1 returns fresh statistics when the document fits" do
      doc = fill(Doc.new(memory_budget: [max_doc_bytes: 50_000_000]), 5)
      assert {:ok, %{total_bytes: total}} = Doc.reclaim_to_budget(doc)
      assert total <= 50_000_000
    end

    test "reclaim_memory/1, free_history_cache/1 and free_diff_calculator/1 are safe to call" do
      doc = fill(Doc.new(), 20)
      assert is_integer(Doc.reclaim_memory(doc))
      assert :ok = Doc.free_history_cache(doc)
      assert :ok = Doc.free_diff_calculator(doc)
      assert Lorax.Text.to_string(Doc.get_text!(doc, "t")) != ""
    end
  end

  describe "spilling" do
    test "a tight budget writes spill files and the document stays correct", %{dir: dir} do
      doc = Doc.new(memory_budget: @budget ++ [spill_dir: dir])
      fill(doc, 200)

      assert [_ | _] = Spill.files(dir)
      stats = Doc.memory_stats(doc)
      assert stats.spilled_disk_bytes > 0

      expected = expected_text(200)
      text = Doc.get_text!(doc, "t")
      assert Lorax.Text.to_string(text) == expected
      assert %{"t" => ^expected} = Doc.get_deep_value(doc)

      snapshot = Doc.export!(doc)
      assert {:ok, copy} = Doc.from_snapshot(snapshot)
      assert Lorax.Text.to_string(Doc.get_text!(copy, "t")) == expected

      assert Doc.reclaim_memory(doc) >= 0
      assert Lorax.Text.to_string(text) == expected
      assert {:ok, nil} = Doc.take_spill_error(doc)
    end

    test "a snapshot restore spills under the budget it was given", %{dir: dir} do
      snapshot = Doc.export!(fill(Doc.new(), 200))
      assert {:ok, doc} = Doc.from_snapshot(snapshot, memory_budget: @budget ++ [spill_dir: dir])

      assert Lorax.Text.to_string(Doc.get_text!(doc, "t")) == expected_text(200)
      assert Doc.reclaim_memory(doc) >= 0
      assert [_ | _] = Spill.files(dir)
      assert Lorax.Text.to_string(Doc.get_text!(doc, "t")) == expected_text(200)
    end

    test "spill files are deleted once the document is garbage collected", %{dir: dir} do
      Task.async(fn ->
        doc = Doc.new(memory_budget: @budget ++ [spill_dir: dir])
        fill(doc, 200)
        assert [_ | _] = Spill.files(dir)
        :ok
      end)
      |> Task.await()

      assert eventually(fn ->
               :erlang.garbage_collect()
               Spill.files(dir) == []
             end)
    end

    test "a fork of a spilling document keeps spilling, in its own files", %{dir: dir} do
      doc = fill(Doc.new(memory_budget: @budget ++ [spill_dir: dir]), 200)
      fork = Doc.fork(doc)
      assert Doc.memory_budget(fork)[:spill_dir] == dir
      assert Lorax.Text.to_string(Doc.get_text!(fork, "t")) == expected_text(200)
    end
  end

  describe "spill errors" do
    setup do
      if System.cmd("id", ["-u"]) |> elem(0) |> String.trim() == "0" do
        {:skip, "directory permissions do not bind root"}
      else
        :ok
      end
    end

    test "a failed spill write emits telemetry and keeps the data", %{dir: dir} do
      doc = fill(Doc.new(memory_budget: @budget ++ [spill_dir: dir]), 100)
      File.chmod!(dir, 0o500)

      handler = "spill-error-#{System.unique_integer([:positive])}"
      test = self()

      :telemetry.attach(
        handler,
        [:lorax, :spill, :error],
        fn event, measurements, metadata, _ ->
          send(test, {:telemetry, event, measurements, metadata})
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      doc = fill_more(doc, 101, 400)

      assert_receive {:telemetry, [:lorax, :spill, :error], %{}, %{doc: ^doc, message: message}},
                     5_000

      assert is_binary(message) and message != ""

      assert Lorax.Text.to_string(Doc.get_text!(doc, "t")) == expected_text(400)
      assert {:ok, _} = Doc.export(doc)
    end

    test "check_errors: false leaves the failure for take_spill_error/1", %{dir: dir} do
      previous = Application.fetch_env(:lorax, :spill)
      Application.put_env(:lorax, :spill, check_errors: false)

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:lorax, :spill, value)
          :error -> Application.delete_env(:lorax, :spill)
        end
      end)

      doc = fill(Doc.new(memory_budget: @budget ++ [spill_dir: dir]), 100)
      File.chmod!(dir, 0o500)
      doc = fill_more(doc, 101, 400)

      assert {:ok, message} = Doc.take_spill_error(doc)
      assert is_binary(message)
      assert {:ok, nil} = Doc.take_spill_error(doc)
    end
  end

  describe "orphan cleanup" do
    test "deletes spill files of other, dead processes and nothing else", %{dir: dir} do
      own = :os.getpid() |> List.to_string()

      orphans = ["loro-kv-99999999-1.sst", "loro-kv-99999998-17.sst"]

      keep = [
        "loro-kv-#{own}-1.sst",
        "notes.txt",
        "loro-kv-99999999-1.sst.tmp",
        "loro-kv-x-1.sst"
      ]

      for name <- orphans ++ keep, do: File.write!(Path.join(dir, name), "x")

      assert {:ok, deleted} = Spill.clean_orphans(dir)
      assert Enum.sort(deleted) == orphans |> Enum.map(&Path.join(dir, &1)) |> Enum.sort()

      assert File.ls!(dir) |> Enum.sort() == Enum.sort(keep)
    end

    @tag :linux
    test "keeps files of live foreign processes", %{dir: dir} do
      if File.dir?("/proc/1") do
        File.write!(Path.join(dir, "loro-kv-1-1.sst"), "x")
        assert {:ok, []} = Spill.clean_orphans(dir)
        assert File.exists?(Path.join(dir, "loro-kv-1-1.sst"))
      end
    end

    test "a missing directory is not an error" do
      assert {:ok, []} = Spill.clean_orphans("/nonexistent/lorax-spill-dir")
      assert [] = Spill.files("/nonexistent/lorax-spill-dir")
    end

    test "files/1 lists spill files of every process", %{dir: dir} do
      File.write!(Path.join(dir, "loro-kv-99999999-1.sst"), "x")
      File.write!(Path.join(dir, "other.txt"), "x")
      assert Spill.files(dir) == [Path.join(dir, "loro-kv-99999999-1.sst")]
    end

    test "the application cleans the configured spill directory on start", %{dir: dir} do
      File.write!(Path.join(dir, "loro-kv-99999999-1.sst"), "x")
      previous = Application.fetch_env(:lorax, :memory_budget)
      Application.put_env(:lorax, :memory_budget, spill_dir: dir)

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:lorax, :memory_budget, value)
          :error -> Application.delete_env(:lorax, :memory_budget)
        end

        Application.stop(:lorax)
        {:ok, _} = Application.ensure_all_started(:lorax)
      end)

      Application.stop(:lorax)
      {:ok, _} = Application.ensure_all_started(:lorax)
      assert Spill.files(dir) == []
    end
  end

  defp line(i), do: "line #{i} " <> String.duplicate("x", 500) <> "\n"

  defp expected_text(count), do: Enum.map_join(count..1//-1, &line/1)

  defp fill(doc, count), do: fill_more(doc, 1, count)

  defp fill_more(doc, from, to) do
    text = Doc.get_text!(doc, "t")

    for i <- from..to//1 do
      Lorax.Text.insert!(text, 0, line(i))
      if rem(i, 10) == 0, do: Doc.commit(doc)
    end

    Doc.commit(doc)
    doc
  end

  defp eventually(fun, attempts \\ 100) do
    cond do
      fun.() -> true
      attempts == 0 -> false
      true -> Process.sleep(50) && eventually(fun, attempts - 1)
    end
  end
end
