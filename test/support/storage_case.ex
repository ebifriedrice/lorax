defmodule Lorax.StorageCase do
  @moduledoc false

  # Conformance tests shared by every storage adapter. Use it with:
  #
  #     use Lorax.StorageCase, adapter: Lorax.Storage.Memory, options: fn dir -> [] end

  defmacro __using__(opts) do
    options = Keyword.fetch!(opts, :options)
    durable = Keyword.get(opts, :durable, false)
    adapter = Keyword.fetch!(opts, :adapter)

    quote do
      use ExUnit.Case, async: true

      @adapter unquote(adapter)
      @durable unquote(durable)
      defp options(dir), do: unquote(options).(dir)

      @moduletag :storage

      setup context do
        dir =
          Path.join(
            System.tmp_dir!(),
            "lorax-storage-#{System.unique_integer([:positive])}"
          )

        File.mkdir_p!(dir)
        on_exit(fn -> File.rm_rf!(dir) end)
        instance = :"Lorax.StorageTest#{System.unique_integer([:positive])}"
        opts = [instance: instance] ++ options(dir)

        state = Lorax.StorageCase.start(@adapter, opts, context)
        {:ok, state: state, dir: dir, opts: opts}
      end

      @adapter_mod @adapter

      test "an unknown document loads empty", %{state: s} do
        assert {:ok, %{snapshot: nil, updates: [], last_seq: 0}} = @adapter_mod.load(s, "nope")
        assert {:ok, []} = @adapter_mod.list(s)
      end

      test "updates load in the order they were appended", %{state: s} do
        for n <- 1..20 do
          assert {:ok, ^n} = @adapter_mod.append_update(s, "d", "u#{n}", durability: :buffered)
        end

        assert {:ok, %{snapshot: nil, updates: updates, last_seq: 20}} = @adapter_mod.load(s, "d")
        assert updates == for(n <- 1..20, do: "u#{n}")
      end

      test "documents are independent and ids may be any binary", %{state: s} do
        ids = ["a", "a/b", <<0, 255, 1>>, "ünï", String.duplicate("x", 150), ""]
        for id <- ids, do: {:ok, 1} = @adapter_mod.append_update(s, id, id <> "!", [])

        for id <- ids do
          assert {:ok, %{updates: [u]}} = @adapter_mod.load(s, id)
          assert u == id <> "!"
        end

        assert {:ok, listed} = @adapter_mod.list(s)
        assert Enum.sort(listed) == Enum.sort(ids)
      end

      test "binaries of every size round trip", %{state: s} do
        big = :crypto.strong_rand_bytes(300_000)
        {:ok, _} = @adapter_mod.append_update(s, "d", big, durability: :sync)
        {:ok, _} = @adapter_mod.append_update(s, "d", <<>>, [])
        assert {:ok, %{updates: [^big, <<>>]}} = @adapter_mod.load(s, "d")
      end

      test "compaction replaces the covered updates by the snapshot", %{state: s} do
        for n <- 1..5, do: @adapter_mod.append_update(s, "d", "u#{n}", [])
        assert :ok = @adapter_mod.compact(s, "d", "snap", :all, durability: :sync)

        assert {:ok, %{snapshot: "snap", updates: [], last_seq: 5}} = @adapter_mod.load(s, "d")
        assert {:ok, 6} = @adapter_mod.append_update(s, "d", "u6", [])

        assert {:ok, %{snapshot: "snap", updates: ["u6"], last_seq: 6}} =
                 @adapter_mod.load(s, "d")
      end

      test "compaction keeps the updates appended after the covered sequence number", %{state: s} do
        for n <- 1..5, do: @adapter_mod.append_update(s, "d", "u#{n}", [])
        assert :ok = @adapter_mod.compact(s, "d", "snap3", 3, [])

        assert {:ok, %{snapshot: "snap3", updates: ["u4", "u5"], last_seq: 5}} =
                 @adapter_mod.load(s, "d")

        assert :ok = @adapter_mod.compact(s, "d", "snap5", 5, [])
        assert {:ok, %{snapshot: "snap5", updates: []}} = @adapter_mod.load(s, "d")
      end

      test "updates appended while compactions run are never lost", %{state: s} do
        writer =
          Task.async(fn ->
            for n <- 1..200, do: {:ok, ^n} = @adapter_mod.append_update(s, "d", "u#{n}", [])
          end)

        compactor =
          Task.async(fn ->
            for _ <- 1..10 do
              {:ok, %{last_seq: last}} = @adapter_mod.load(s, "d")
              :ok = @adapter_mod.compact(s, "d", "snap-at-#{last}", last, [])
            end
          end)

        Task.await(writer, 30_000)
        Task.await(compactor, 30_000)

        assert {:ok, %{snapshot: snapshot, updates: updates, last_seq: 200}} =
                 @adapter_mod.load(s, "d")

        covered =
          String.replace_prefix(snapshot || "snap-at-0", "snap-at-", "") |> String.to_integer()

        assert updates == for(n <- (covered + 1)..200//1, do: "u#{n}")
      end

      test "delete removes a document and its sequence numbers", %{state: s} do
        {:ok, _} = @adapter_mod.append_update(s, "d", "u", [])
        {:ok, _} = @adapter_mod.append_update(s, "keep", "k", [])
        :ok = @adapter_mod.compact(s, "d", "snap", :all, [])
        assert :ok = @adapter_mod.delete(s, "d")
        assert :ok = @adapter_mod.delete(s, "never existed")

        assert {:ok, %{snapshot: nil, updates: [], last_seq: 0}} = @adapter_mod.load(s, "d")
        assert {:ok, ["keep"]} = @adapter_mod.list(s)
        assert {:ok, 1} = @adapter_mod.append_update(s, "d", "again", [])
      end

      test "list reports documents that only have a snapshot", %{state: s} do
        :ok = @adapter_mod.compact(s, "s", "snap", :all, [])
        assert {:ok, ["s"]} = @adapter_mod.list(s)
      end

      if @durable do
        test "a reopened storage still has the data", %{state: s, opts: opts} = context do
          for n <- 1..3, do: @adapter_mod.append_update(s, "d", "u#{n}", durability: :sync)
          :ok = @adapter_mod.compact(s, "d", "snap", 2, durability: :sync)
          {:ok, _} = @adapter_mod.append_update(s, "d", "u4", [])

          Lorax.StorageCase.stop(context)
          s2 = Lorax.StorageCase.start(@adapter, opts, context)

          assert {:ok, %{snapshot: "snap", updates: ["u3", "u4"], last_seq: 4}} =
                   @adapter_mod.load(s2, "d")

          assert {:ok, 5} = @adapter_mod.append_update(s2, "d", "u5", [])
        end
      end
    end
  end

  def start(adapter, opts, _context) do
    Code.ensure_loaded!(adapter)

    if function_exported?(adapter, :child_spec, 1) do
      spec = Map.put(adapter.child_spec(opts), :id, {adapter, make_ref()})
      pid = ExUnit.Callbacks.start_supervised!(spec)
      Process.put({__MODULE__, :child}, {spec.id, pid})
    end

    {:ok, state} = adapter.init(opts)
    state
  end

  def stop(_context) do
    case Process.get({__MODULE__, :child}) do
      {id, _pid} -> ExUnit.Callbacks.stop_supervised!(id)
      nil -> :ok
    end
  end
end
