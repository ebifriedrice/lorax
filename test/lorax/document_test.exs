defmodule Lorax.DocumentTest do
  use ExUnit.Case, async: true

  import Lorax.TestHelpers

  alias Lorax.Document

  defp start_instance(opts \\ []) do
    name = unique_name()
    start_supervised!({Lorax, [name: name] ++ opts})
    name
  end

  describe "with no configuration" do
    test "open, edit, read and value work" do
      lorax = start_instance()
      assert {:ok, doc} = Lorax.open(lorax, "a")
      assert is_pid(doc)

      assert :ok = append(doc, "body", "Hello")
      assert Document.value(doc) == %{"body" => "Hello"}

      assert Document.read(doc, fn d ->
               {:ok, t} = Lorax.Doc.get_text(d, "body")
               Lorax.Text.to_string(t)
             end) == "Hello"

      assert Document.version(doc) |> map_size() == 1
      assert {:ok, snapshot} = Document.export(doc)
      assert {:ok, copy} = Lorax.Doc.from_snapshot(snapshot)
      assert Lorax.Doc.get_deep_value(copy) == %{"body" => "Hello"}
    end

    test "edit returns the result of the function and passes commit options" do
      lorax = start_instance()
      {:ok, doc} = Lorax.open(lorax, "a")
      Document.subscribe(doc)

      result =
        Document.edit(
          doc,
          fn d ->
            {:ok, m} = Lorax.Doc.get_map(d, "m")
            :ok = Lorax.Map.put(m, "k", 1)
            :done
          end,
          origin: "test-origin",
          message: "first"
        )

      assert result == :done
      assert_receive {:lorax, "a", %Lorax.Event{by: :local, origin: "test-origin"}}
      assert Document.value(doc) == %{"m" => %{"k" => 1}}
    end

    test "an edit that changes nothing stores and sends nothing" do
      lorax = start_instance()
      {:ok, doc} = Lorax.open(lorax, "a")
      assert Document.edit(doc, fn _ -> :noop end) == :noop
      assert %{last_seq: 0, since_compact: 0} = Document.stats(doc)
    end

    test "open finds the same process, whereis and close" do
      lorax = start_instance()
      assert Lorax.whereis(lorax, "a") == nil
      {:ok, doc} = Lorax.open(lorax, "a")
      assert {:ok, ^doc} = Lorax.open(lorax, "a")
      assert Lorax.whereis(lorax, "a") == doc

      ref = Process.monitor(doc)
      assert :ok = Lorax.close(lorax, "a")
      assert_receive {:DOWN, ^ref, :process, ^doc, :normal}
      assert Lorax.whereis(lorax, "a") == nil
      assert :ok = Lorax.close(lorax, "a")
    end

    test "concurrent opens of one id all get the same process" do
      lorax = start_instance()

      pids =
        1..30
        |> Task.async_stream(fn _ -> Lorax.open(lorax, "race") end, max_concurrency: 30)
        |> Enum.map(fn {:ok, {:ok, pid}} -> pid end)

      assert length(Enum.uniq(pids)) == 1
    end

    test "opening on an instance that is not running raises" do
      assert_raise ArgumentError, ~r/not started/, fn -> Lorax.open(:nope_not_running, "a") end
    end

    test "invalid options raise" do
      lorax = start_instance()

      assert_raise NimbleOptions.ValidationError, fn ->
        Lorax.open(lorax, "a", compact_every: 0)
      end
    end

    test "instances are independent" do
      a = start_instance()
      b = start_instance()
      {:ok, da} = Lorax.open(a, "same")
      {:ok, db} = Lorax.open(b, "same")
      refute da == db
      append(da, "t", "only in a")
      assert Document.value(db) == %{}
    end
  end

  describe "persistence" do
    for {label, storage} <- [
          memory: nil,
          file: :file,
          rocksdb: :rocksdb
        ] do
      test "documents survive close and open (#{label})" do
        storage =
          case unquote(storage) do
            nil -> {Lorax.Storage.Memory, []}
            :file -> {Lorax.Storage.File, dir: tmp_dir()}
            :rocksdb -> {Lorax.Storage.RocksDB, path: Path.join(tmp_dir(), "db")}
          end

        lorax = start_instance(storage: storage)
        {:ok, doc} = Lorax.open(lorax, "persist me")
        append(doc, "t", "one ")
        append(doc, "t", "two")
        assert :ok = Lorax.close(lorax, "persist me")

        {:ok, doc} = Lorax.open(lorax, "persist me")
        assert text(doc, "t") == "one two"
        assert {:ok, ["persist me"]} = Lorax.list(lorax)
      end
    end

    for {label, storage} <- [file: :file, rocksdb: :rocksdb] do
      test "documents survive the restart of the instance (#{label})" do
        dir = tmp_dir()

        storage =
          case unquote(storage) do
            :file -> {Lorax.Storage.File, dir: dir}
            :rocksdb -> {Lorax.Storage.RocksDB, path: Path.join(dir, "db")}
          end

        name = unique_name()
        child = Supervisor.child_spec({Lorax, name: name, storage: storage}, id: :first)
        start_supervised!(child)
        {:ok, doc} = Lorax.open(name, "d", durability: :sync)
        append(doc, "t", "kept")
        stop_supervised!(:first)

        start_supervised!(
          Supervisor.child_spec({Lorax, name: name, storage: storage}, id: :second)
        )

        {:ok, doc} = Lorax.open(name, "d")
        assert text(doc, "t") == "kept"
      end
    end

    test "every update is appended right away and compaction happens after compact_every" do
      lorax = start_instance()
      {:ok, doc} = Lorax.open(lorax, "c", compact_every: 3)

      append(doc, "t", "a")
      append(doc, "t", "b")
      assert %{last_seq: 2, since_compact: 2} = Document.stats(doc)
      {mod, state} = Lorax.Instance.fetch!(lorax).storage
      assert {:ok, %{snapshot: nil, updates: [_, _]}} = mod.load(state, "c")

      append(doc, "t", "c")
      assert %{last_seq: 3, since_compact: 0} = Document.stats(doc)
      assert {:ok, %{snapshot: snapshot, updates: []}} = mod.load(state, "c")
      assert is_binary(snapshot)

      append(doc, "t", "d")
      assert {:ok, %{updates: [_]}} = mod.load(state, "c")
      assert text(doc, "t") == "abcd"
    end

    test "closing compacts the log" do
      lorax = start_instance()
      {:ok, doc} = Lorax.open(lorax, "c")
      for _ <- 1..5, do: append(doc, "t", "x")
      :ok = Lorax.close(lorax, "c")

      {mod, state} = Lorax.Instance.fetch!(lorax).storage
      assert {:ok, %{snapshot: snapshot, updates: []}} = mod.load(state, "c")
      assert is_binary(snapshot)
    end

    test "apply_update persists and broadcasts, and ignores bytes it already has" do
      lorax = start_instance()
      {:ok, doc} = Lorax.open(lorax, "u")
      Document.subscribe(doc)

      remote = Lorax.Doc.new(peer_id: 99)
      {:ok, t} = Lorax.Doc.get_text(remote, "t")
      :ok = Lorax.Text.insert(t, 0, "remote")
      :ok = Lorax.Doc.commit(remote)
      update = Lorax.Doc.export!(remote, {:updates, %{}})

      assert {:ok, %{pending: nil}} = Document.apply_update(doc, update)
      assert_receive {:lorax, "u", %Lorax.Event{by: :import}}
      assert text(doc, "t") == "remote"
      assert %{last_seq: 1} = Document.stats(doc)

      assert {:ok, _} = Document.apply_update(doc, update)
      assert %{last_seq: 1} = Document.stats(doc)
      assert {:ok, _} = Document.apply_update(doc, [update])
      assert %{last_seq: 1} = Document.stats(doc)
    end

    test "garbage updates are rejected without side effects" do
      lorax = start_instance()
      {:ok, doc} = Lorax.open(lorax, "u")
      assert {:error, %Lorax.Error{}} = Document.apply_update(doc, "not an update")
      assert %{last_seq: 0} = Document.stats(doc)
    end

    test "a deterministic peer id is used" do
      lorax = start_instance()
      {:ok, doc} = Lorax.open(lorax, "p", peer_id: 4242)
      append(doc, "t", "x")
      assert Document.version(doc) == %{4242 => 1}
    end

    test "delete removes the document from the storage" do
      lorax = start_instance()
      {:ok, doc} = Lorax.open(lorax, "gone")
      append(doc, "t", "x")
      assert :ok = Lorax.delete(lorax, "gone")
      refute Process.alive?(doc)
      assert {:ok, []} = Lorax.list(lorax)
      {:ok, doc} = Lorax.open(lorax, "gone")
      assert Document.value(doc) == %{}
    end

    test "a failing load is reported by open" do
      defmodule BrokenStorage do
        @behaviour Lorax.Storage
        def init(_), do: {:ok, nil}
        def load(_, _), do: {:error, :boom}
        def append_update(_, _, _, _), do: {:error, :boom}
        def compact(_, _, _, _, _), do: {:error, :boom}
        def delete(_, _), do: :ok
        def list(_), do: {:ok, []}
      end

      lorax = start_instance(storage: {BrokenStorage, []})
      assert {:error, :boom} = Lorax.open(lorax, "a")
      assert Lorax.whereis(lorax, "a") == nil
    end

    test "a storage that cannot append makes the edit fail and the document restart" do
      defmodule FullStorage do
        @behaviour Lorax.Storage
        def init(_), do: {:ok, nil}
        def load(_, _), do: {:ok, %{snapshot: nil, updates: [], last_seq: 0}}
        def append_update(_, _, _, _), do: {:error, :disk_full}
        def compact(_, _, _, _, _), do: :ok
        def delete(_, _), do: :ok
        def list(_), do: {:ok, []}
      end

      lorax = start_instance(storage: {FullStorage, []})
      {:ok, doc} = Lorax.open(lorax, "a")
      Process.flag(:trap_exit, true)
      assert {{:storage_error, :disk_full}, _} = catch_exit(append(doc, "t", "x"))
    end
  end

  describe "lifecycle" do
    test "an idle document compacts, stops and loads again" do
      lorax = start_instance()
      {:ok, doc} = Lorax.open(lorax, "idle", idle_timeout: 30)
      append(doc, "t", "still here")
      ref = Process.monitor(doc)
      assert_receive {:DOWN, ^ref, :process, ^doc, :normal}, 2_000

      {mod, state} = Lorax.Instance.fetch!(lorax).storage
      assert {:ok, %{snapshot: snapshot, updates: []}} = mod.load(state, "idle")
      assert is_binary(snapshot)

      {:ok, again} = Lorax.open(lorax, "idle")
      refute again == doc
      assert text(again, "t") == "still here"
    end

    test "a document with subscribers does not idle out" do
      lorax = start_instance()
      {:ok, doc} = Lorax.open(lorax, "idle", idle_timeout: 20)
      Document.subscribe(doc)
      ref = Process.monitor(doc)
      refute_receive {:DOWN, ^ref, _, _, _}, 150
      Document.unsubscribe(doc)
      assert_receive {:DOWN, ^ref, :process, ^doc, :normal}, 2_000
    end

    test "a crashed document restarts and reloads from the storage" do
      lorax = start_instance()
      {:ok, doc} = Lorax.open(lorax, "crash")
      append(doc, "t", "survives")
      Process.exit(doc, :kill)

      new = eventually(fn -> (pid = Lorax.whereis(lorax, "crash")) && pid != doc && pid end)
      assert text(new, "t") == "survives"
    end

    test "a raising edit is rolled back and re-raised in the caller, the process survives" do
      lorax = start_instance()
      {:ok, doc} = Lorax.open(lorax, "r", peer_id: 77, undo: true)
      Document.subscribe(doc)
      append(doc, "t", "ok")
      assert_receive {:lorax, "r", _}
      before = Document.stats(doc)
      version = Document.version(doc)

      error =
        assert_raise RuntimeError, "bug", fn ->
          Document.edit(doc, fn d ->
            {:ok, t} = Lorax.Doc.get_text(d, "t")
            :ok = Lorax.Text.insert(t, 0, "lost")
            raise "bug"
          end)
        end

      assert error.message == "bug"
      assert Lorax.whereis(lorax, "r") == doc
      assert Process.alive?(doc)
      assert Document.value(doc) == %{"t" => "ok"}
      assert Document.version(doc) == version
      assert Document.stats(doc) == before
      refute_receive {:lorax, "r", _}, 100

      {mod, state} = Lorax.Instance.fetch!(lorax).storage
      assert {:ok, %{updates: [_]}} = mod.load(state, "r")

      append(doc, "t", "!")
      assert_receive {:lorax, "r", %Lorax.Event{by: :local}}
      assert text(doc, "t") == "ok!"
      assert Document.stats(doc).subscribers == 1
      assert %{77 => _} = Document.version(doc)
      assert {:ok, true} = Document.undo(doc)
      assert text(doc, "t") == "ok"
    end

    test "the stacktrace of the failure is the original one" do
      lorax = start_instance()
      {:ok, doc} = Lorax.open(lorax, "r")

      {_, stacktrace} =
        try do
          Document.edit(doc, fn _ -> raise "bug" end)
        rescue
          e -> {e, __STACKTRACE__}
        end

      assert Enum.any?(stacktrace, fn {mod, _, _, _} -> mod == __MODULE__ end)
    end

    test "a rolled back edit sends nothing to the cluster" do
      scope = unique_name("Lorax.TestScope")
      a = unique_name()
      b = unique_name()
      start_supervised!(Supervisor.child_spec({Lorax, name: a, scope: scope}, id: :a))
      start_supervised!(Supervisor.child_spec({Lorax, name: b, scope: scope}, id: :b))
      {:ok, da} = Lorax.open(a, "x", sync_interval: :infinity)
      {:ok, db} = Lorax.open(b, "x", sync_interval: :infinity)

      assert_raise RuntimeError, fn ->
        Document.edit(da, fn d ->
          {:ok, t} = Lorax.Doc.get_text(d, "t")
          :ok = Lorax.Text.insert(t, 0, "never")
          Lorax.Doc.commit(d)
          raise "bug"
        end)
      end

      assert Document.value(da) == %{}
      assert Document.stats(da).peers == 1
      append(da, "t", "real")
      eventually(fn -> text(db, "t") == "real" end)
      assert text(da, "t") == "real"
    end

    test "a throw or an exit in an edit is rethrown or exited in the caller" do
      lorax = start_instance()
      {:ok, doc} = Lorax.open(lorax, "r")
      append(doc, "t", "ok")

      assert catch_throw(Document.edit(doc, fn _ -> throw(:ball) end)) == :ball
      assert catch_exit(Document.edit(doc, fn _ -> exit(:nope) end)) == :nope
      assert Lorax.whereis(lorax, "r") == doc
      assert Document.value(doc) == %{"t" => "ok"}
    end

    test "a failing read leaves the document alone" do
      lorax = start_instance()
      {:ok, doc} = Lorax.open(lorax, "r")
      append(doc, "t", "ok")

      assert_raise ArgumentError, fn ->
        Document.read(doc, fn _ -> raise ArgumentError, "x" end)
      end

      assert catch_throw(Document.read(doc, fn _ -> throw(:ball) end)) == :ball
      assert catch_exit(Document.read(doc, fn _ -> exit(:nope) end)) == :nope
      assert Lorax.whereis(lorax, "r") == doc
      assert text(doc, "t") == "ok"
    end

    test "hibernation and infinite timeouts are accepted" do
      lorax = start_instance()

      {:ok, doc} =
        Lorax.open(lorax, "h",
          hibernate_after: 10,
          idle_timeout: :infinity,
          sync_interval: :infinity
        )

      append(doc, "t", "x")

      eventually(fn ->
        match?(
          {:current_function, {m, f, _}}
          when {m, f} in [{:erlang, :hibernate}, {:gen_server, :loop_hibernate}],
          Process.info(doc, :current_function)
        )
      end)

      assert text(doc, "t") == "x"
    end

    test "options layer: call over instance over configuration" do
      lorax = start_instance(document: [compact_every: 7, durability: :sync])
      {:ok, a} = Lorax.open(lorax, "a")
      {:ok, b} = Lorax.open(lorax, "b", compact_every: 2)

      assert :sys.get_state(a).settings |> Map.take([:compact_every, :durability, :idle_timeout]) ==
               %{compact_every: 7, durability: :sync, idle_timeout: 600_000}

      assert :sys.get_state(b).settings.compact_every == 2
    end
  end

  describe "subscriptions" do
    test "subscribers see local and imported changes and are cleaned up when they exit" do
      lorax = start_instance()
      {:ok, doc} = Lorax.open(lorax, "s")
      assert :ok = Document.subscribe(doc)
      assert :ok = Document.subscribe(doc)
      append(doc, "t", "x")
      assert_receive {:lorax, "s", %Lorax.Event{by: :local}}
      refute_receive {:lorax, "s", _}, 50

      parent = self()

      sub =
        spawn(fn ->
          Document.subscribe(doc)
          send(parent, :subscribed)
          receive do: (:stop -> :ok)
        end)

      assert_receive :subscribed
      assert Document.stats(doc).subscribers == 2
      ref = Process.monitor(sub)
      send(sub, :stop)
      assert_receive {:DOWN, ^ref, _, _, _}
      eventually(fn -> Document.stats(doc).subscribers == 1 end)

      assert :ok = Document.unsubscribe(doc)
      append(doc, "t", "y")
      refute_receive {:lorax, "s", _}, 100
    end
  end

  describe "undo" do
    test "undo and redo are changes of their own" do
      lorax = start_instance()
      {:ok, doc} = Lorax.open(lorax, "undo", undo: true)
      append(doc, "t", "one")
      append(doc, "t", " two")
      assert text(doc, "t") == "one two"
      %{last_seq: before} = Document.stats(doc)

      assert {:ok, true} = Document.undo(doc)
      assert text(doc, "t") == "one"
      assert Document.stats(doc).last_seq > before

      assert {:ok, true} = Document.redo(doc)
      assert text(doc, "t") == "one two"

      :ok = Lorax.close(lorax, "undo")
      {:ok, doc} = Lorax.open(lorax, "undo")
      assert text(doc, "t") == "one two"
    end

    test "without an undo manager" do
      lorax = start_instance()
      {:ok, doc} = Lorax.open(lorax, "undo")
      assert {:error, :undo_disabled} = Document.undo(doc)
      assert {:error, :undo_disabled} = Document.redo(doc)
    end

    test "undo options are passed on" do
      lorax = start_instance()
      {:ok, doc} = Lorax.open(lorax, "undo", undo: [max_undo_steps: 1])
      for _ <- 1..3, do: append(doc, "t", "x")
      assert {:ok, true} = Document.undo(doc)
      assert {:ok, false} = Document.undo(doc)
    end
  end

  describe "telemetry" do
    test "spans and events are emitted" do
      lorax = start_instance()
      id = {__MODULE__, make_ref()}
      parent = self()

      events = [
        [:lorax, :document, :load, :stop],
        [:lorax, :document, :edit, :stop],
        [:lorax, :document, :compact, :stop],
        [:lorax, :document, :apply_update, :stop],
        [:lorax, :storage, :append]
      ]

      :telemetry.attach_many(
        id,
        events,
        fn e, m, meta, _ -> send(parent, {:t, e, m, meta}) end,
        nil
      )

      on_exit(fn -> :telemetry.detach(id) end)

      {:ok, doc} = Lorax.open(lorax, "tele")

      assert_receive {:t, [:lorax, :document, :load, :stop], _,
                      %{doc_id: "tele", instance: ^lorax}}

      append(doc, "t", "x")
      assert_receive {:t, [:lorax, :document, :edit, :stop], %{duration: _}, %{doc_id: "tele"}}
      assert_receive {:t, [:lorax, :storage, :append], %{bytes: bytes}, %{seq: 1}} when bytes > 0
      :ok = Document.compact(doc)
      assert_receive {:t, [:lorax, :document, :compact, :stop], _, %{doc_id: "tele"}}
      Document.apply_update(doc, Lorax.Doc.export!(Lorax.Doc.new(), :snapshot))
      assert_receive {:t, [:lorax, :document, :apply_update, :stop], _, _}
    end
  end
end
