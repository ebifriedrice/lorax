defmodule Lorax.Document do
  @moduledoc """
  A process that owns one `Lorax.Doc`, persists it and keeps it in sync with its copies.

  Start documents with `Lorax.open/3`; the process is supervised by the instance, registered
  under the document id and found again with `Lorax.whereis/2`. All access to the document goes
  through the functions of this module, so editing is serialized and every change, wherever it
  comes from, is committed, persisted, announced to subscribers and shared with the other
  copies of the document in the cluster. The reasoning is in
  [Processes, storage and sync](processes_storage_and_sync.md).

      {:ok, doc} = Lorax.open(MyApp.Lorax, "notes/1")

      Lorax.Document.edit(doc, fn d ->
        {:ok, text} = Lorax.Doc.get_text(d, "body")
        Lorax.Text.insert(text, 0, "Hello")
      end)

      Lorax.Document.value(doc)
      #=> %{"body" => "Hello"}

  ## Persistence

  The document loads its snapshot and updates from the instance's `Lorax.Storage` when it
  starts. Every update, local or imported, is appended to the storage as soon as it exists.
  After `:compact_every` appended updates, and when the process stops, a snapshot replaces the
  log. A crash therefore loses nothing that `edit/3` or `apply_update/3` had acknowledged
  (with `durability: :sync` even across a power loss), and the process restarts from storage.
  The document is not restarted after a normal stop, such as `Lorax.close/2` or the idle timeout.

  ## Options

  The options of `Lorax.open/3`, which default to the options of the instance and then to
  `Lorax.Config`:

  #{NimbleOptions.docs(Lorax.Document.Options.schema())}

  ## Messages

  After `subscribe/2` the process receives `{:lorax, doc_id, %Lorax.Event{}}` for every change
  to the document, whether it was made through `edit/3`, `undo/1`, `apply_update/3` or arrived
  from another copy. The event's `:by` is `:local` or `:import`. Subscribers are monitored and
  removed when they exit. They are not restored if the document process restarts after a
  crash; subscribe again when `Lorax.whereis/2` gives a new pid.

  ## Telemetry

  See `Lorax.Telemetry` for `[:lorax, :document, :load | :edit | :compact | :apply_update]`,
  `[:lorax, :storage, :append]` and `[:lorax, :sync, :update_received]`.
  """

  use GenServer, restart: :transient

  require Logger

  alias Lorax.{Doc, UndoManager, VersionVector}

  @call_timeout 15_000

  @typedoc "A document server: a pid or a registered name."
  @type server :: GenServer.server()

  defstruct [
    :instance,
    :id,
    :storage,
    :doc,
    :undo,
    :event_sub,
    :scope,
    :settings,
    :idle_timer,
    :anti_entropy_timer,
    :pg_ref,
    :load_error,
    last_seq: 0,
    since_compact: 0,
    subscribers: %{}
  ]

  ## Client

  @doc false
  def start_link({instance, id, opts}) do
    registry = Lorax.Instance.registry(instance)
    hibernate = Keyword.fetch!(opts, :hibernate_after)

    gen_opts =
      [name: {:via, Registry, {registry, id}}] ++
        if hibernate == :infinity, do: [], else: [hibernate_after: hibernate]

    GenServer.start_link(__MODULE__, {instance, id, opts}, gen_opts)
  end

  @doc """
  Runs `fun.(doc)` inside the document process, commits, and returns what `fun` returned.

  `fun` receives the `Lorax.Doc` and edits it with the container functions. When it returns,
  the staged operations are committed, the resulting update is appended to the storage and sent
  to subscribers and to the other copies in the cluster, and only then does `edit/3` return.
  If `fun` makes no change nothing is stored or sent.

  Keep `fun` short, it blocks the document. If `fun` raises, throws or exits, the document
  process survives: it drops everything the function did and returns to its last stored state,
  sends nothing to subscribers, peers or the storage, and the failure is re-raised, thrown or
  exited in the calling process with the original stacktrace, as `Agent.get/3` would. The
  document keeps its pid, its subscribers, its cluster membership and its peer id. It is rebuilt
  from the storage, which costs a load, and an undo manager starts again with an empty history.
  If the storage fails to take an update, the caller exits with `{:storage_error, reason}` and
  the document restarts from what is stored.

  Options:

    * `:message` - a commit message, kept in the change history.
    * `:origin` - a string reported to subscribers as the `:origin` of the event.
    * `:timeout` - how long to wait for the document, in milliseconds. Defaults to `15_000`.

  The handle passed to `fun` is valid only inside it. Do not keep it or send it to another
  process.
  """
  @spec edit(server(), (Doc.t() -> result), keyword()) :: result when result: term()
  def edit(server, fun, opts \\ []) when is_function(fun, 1) do
    {timeout, opts} = Keyword.pop(opts, :timeout, @call_timeout)

    server
    |> GenServer.call({:edit, fun, Keyword.take(opts, [:message, :origin])}, timeout)
    |> unwrap()
  end

  defp unwrap({:ok, result}), do: result
  defp unwrap({:raised, kind, reason, stacktrace}), do: :erlang.raise(kind, reason, stacktrace)

  @doc """
  Runs `fun.(doc)` inside the document process and returns its result, without committing.

  Use it for reads that need several steps, such as walking containers. `fun` must not modify
  the document; use `edit/3` for that. If `fun` raises, throws or exits, the document process
  is not affected and the failure is re-raised, thrown or exited in the caller.
  """
  @spec read(server(), (Doc.t() -> result), keyword()) :: result when result: term()
  def read(server, fun, opts \\ []) when is_function(fun, 1) do
    server
    |> GenServer.call({:read, fun}, Keyword.get(opts, :timeout, @call_timeout))
    |> unwrap()
  end

  @doc "Returns the whole document as plain Elixir data, see `Lorax.Doc.get_deep_value/1`."
  @spec value(server()) :: term()
  def value(server), do: GenServer.call(server, :value, @call_timeout)

  @doc """
  Exports the document with `Lorax.Doc.export/2`; `mode` defaults to `:snapshot`.
  """
  @spec export(server(), Doc.export_mode()) :: {:ok, binary()} | {:error, Lorax.Error.t()}
  def export(server, mode \\ :snapshot),
    do: GenServer.call(server, {:export, mode}, @call_timeout)

  @doc """
  Returns the version vector of the document's operation log, as `Lorax.Doc.oplog_vv/1`.
  """
  @spec version(server()) :: Doc.version_vector()
  def version(server), do: GenServer.call(server, :version, @call_timeout)

  @doc """
  Imports one update, or a list of them, as received from a client or another system.

  The updates are persisted as they arrived, announced to subscribers and, unless
  `broadcast: false`, sent to the other copies of the document in the cluster. Importing
  bytes the document already has is harmless and stores nothing.

  Returns the import status of `Lorax.Doc.import/3`. Updates that depend on operations the
  document does not have yet are kept pending by Loro and stored, so they apply once the
  missing operations arrive.

  Options: `:origin` (a string for the events), `:broadcast` (default `true`), `:timeout`.
  """
  @spec apply_update(server(), binary() | [binary()], keyword()) ::
          {:ok, Doc.import_status()} | {:error, Lorax.Error.t()}
  def apply_update(server, update, opts \\ []) when is_binary(update) or is_list(update) do
    {timeout, opts} = Keyword.pop(opts, :timeout, @call_timeout)
    GenServer.call(server, {:apply_update, update, opts}, timeout)
  end

  @doc """
  Subscribes `pid` (the caller by default) to the changes of the document.

  See "Messages" in the module documentation. Subscribing twice is the same as once.
  """
  @spec subscribe(server(), pid()) :: :ok
  def subscribe(server, pid \\ self()) when is_pid(pid),
    do: GenServer.call(server, {:subscribe, pid}, @call_timeout)

  @doc "Removes the subscription of `pid` (the caller by default)."
  @spec unsubscribe(server(), pid()) :: :ok
  def unsubscribe(server, pid \\ self()) when is_pid(pid),
    do: GenServer.call(server, {:unsubscribe, pid}, @call_timeout)

  @doc """
  Undoes the last local step of an undo-enabled document (`undo: true` in `Lorax.open/3`).

  Returns `{:ok, true}` when operations were generated, `{:ok, false}` when there was nothing
  to undo, and `{:error, :undo_disabled}` when the document has no undo manager. The undo is
  a regular change: it is persisted, announced and synced.
  """
  @spec undo(server()) :: {:ok, boolean()} | {:error, :undo_disabled | Lorax.Error.t()}
  def undo(server), do: GenServer.call(server, :undo, @call_timeout)

  @doc "Redoes the last undone step. Returns like `undo/1`."
  @spec redo(server()) :: {:ok, boolean()} | {:error, :undo_disabled | Lorax.Error.t()}
  def redo(server), do: GenServer.call(server, :redo, @call_timeout)

  @doc """
  Writes a snapshot now and drops the updates it covers.

  This happens by itself after `:compact_every` updates and on shutdown; call it to bound the
  size of the log at a moment of your choosing.
  """
  @spec compact(server()) :: :ok | {:error, term()}
  def compact(server), do: GenServer.call(server, :compact, :infinity)

  @doc """
  Returns bookkeeping numbers: the id, the sequence number of the last appended update, the
  number of updates since the last compaction and the number of subscribers.
  """
  @spec stats(server()) :: %{
          id: binary(),
          last_seq: non_neg_integer(),
          since_compact: non_neg_integer(),
          subscribers: non_neg_integer(),
          peers: non_neg_integer()
        }
  def stats(server), do: GenServer.call(server, :stats, @call_timeout)

  @doc false
  # Stops the document without the final snapshot, ahead of its removal from the storage.
  def discard(server), do: GenServer.call(server, :discard, :infinity)

  @doc false
  def ready(server), do: GenServer.call(server, :ready, @call_timeout)

  ## Server

  @impl true
  def init({instance, id, opts}) do
    Process.flag(:trap_exit, true)
    info = Lorax.Instance.fetch!(instance)
    settings = Map.new(opts)

    state = %__MODULE__{
      instance: instance,
      id: id,
      storage: info.storage,
      scope: info.scope,
      settings: settings
    }

    {:ok, reset_idle(state), {:continue, :load}}
  end

  @impl true
  def handle_continue(:load, state) do
    meta = %{instance: state.instance, doc_id: state.id}

    result =
      :telemetry.span([:lorax, :document, :load], meta, fn ->
        result = load(state)
        {result, Map.put(meta, :result, if(match?({:ok, _}, result), do: :ok, else: :error))}
      end)

    case result do
      {:ok, state} ->
        {:noreply, state |> join_cluster() |> schedule_anti_entropy()}

      {:error, reason} ->
        {:noreply, %{state | load_error: reason}}
    end
  end

  defp load(state) do
    {mod, st} = state.storage
    s = state.settings

    with {:ok, %{snapshot: snapshot, updates: updates, last_seq: last_seq}} <-
           mod.load(st, state.id),
         {:ok, doc} <- new_doc(s),
         :ok <- import_stored(doc, snapshot, updates),
         {:ok, event_sub} <- Lorax.Events.subscribe(doc, self()) do
      undo =
        case s.undo do
          nil -> nil
          true -> UndoManager.new(doc)
          false -> nil
          opts when is_list(opts) -> UndoManager.new(doc, opts)
        end

      {:ok,
       %{
         state
         | doc: doc,
           undo: undo,
           event_sub: event_sub,
           last_seq: last_seq,
           since_compact: length(updates)
       }}
    end
  end

  defp new_doc(s) do
    opts =
      for key <- [:peer_id, :memory_budget, :record_timestamp, :change_merge_interval],
          Map.get(s, key) != nil,
          do: {key, s[key]}

    {:ok, Doc.new(opts)}
  rescue
    error -> {:error, error}
  end

  defp import_stored(doc, snapshot, updates) do
    with :ok <- if(snapshot, do: ok(Doc.import(doc, snapshot)), else: :ok) do
      if updates == [], do: :ok, else: ok(Doc.import_batch(doc, updates))
    end
  end

  defp ok({:ok, _}), do: :ok
  defp ok({:error, _} = error), do: error

  # A document that failed to load stays up just long enough to tell whoever is waiting.
  @impl true
  def handle_call(_request, _from, %{load_error: reason} = state) when reason != nil do
    {:stop, {:shutdown, {:load_failed, reason}}, {:error, reason}, state}
  end

  def handle_call(:ready, _from, state), do: {:reply, :ok, state}

  def handle_call({:edit, fun, commit_opts}, _from, state) do
    meta = %{instance: state.instance, doc_id: state.id}

    :telemetry.span([:lorax, :document, :edit], meta, fn ->
      before = Doc.oplog_vv(state.doc)

      try do
        result = fun.(state.doc)
        Doc.commit(state.doc, commit_opts)
        {:ok, result}
      catch
        kind, reason -> {:raised, kind, reason, __STACKTRACE__}
      end
      |> case do
        {:ok, result} ->
          state = capture(state, before)
          {reply({:ok, result}, state), meta}

        {:raised, _, _, _} = failure ->
          {rollback(failure, state), Map.put(meta, :result, :error)}
      end
    end)
  end

  def handle_call({:read, fun}, _from, state) do
    result =
      try do
        {:ok, fun.(state.doc)}
      catch
        kind, reason -> {:raised, kind, reason, __STACKTRACE__}
      end

    reply(result, state)
  end

  def handle_call(:value, _from, state), do: reply(Doc.get_deep_value(state.doc), state)
  def handle_call({:export, mode}, _from, state), do: reply(Doc.export(state.doc, mode), state)
  def handle_call(:version, _from, state), do: reply(Doc.oplog_vv(state.doc), state)

  def handle_call({:apply_update, update, opts}, _from, state) do
    meta = %{instance: state.instance, doc_id: state.id}

    {result, state} =
      :telemetry.span([:lorax, :document, :apply_update], meta, fn ->
        {result, state} =
          import_update(state, update, opts[:origin], opts[:broadcast] != false, true)

        {{result, state}, meta}
      end)

    reply(result, state)
  end

  def handle_call({:subscribe, pid}, _from, state) do
    subscribers =
      Map.put_new_lazy(state.subscribers, pid, fn -> Process.monitor(pid) end)

    reply(:ok, %{state | subscribers: subscribers})
  end

  def handle_call({:unsubscribe, pid}, _from, state) do
    case Map.pop(state.subscribers, pid) do
      {nil, _} ->
        reply(:ok, state)

      {ref, subscribers} ->
        Process.demonitor(ref, [:flush])
        reply(:ok, %{state | subscribers: subscribers})
    end
  end

  def handle_call(action, _from, %{undo: nil} = state) when action in [:undo, :redo],
    do: reply({:error, :undo_disabled}, state)

  def handle_call(action, _from, state) when action in [:undo, :redo] do
    before = Doc.oplog_vv(state.doc)
    result = apply(UndoManager, action, [state.undo])
    reply(result, capture(state, before))
  end

  def handle_call(:discard, _from, state),
    do: {:stop, :normal, :ok, %{state | since_compact: 0}}

  def handle_call(:compact, _from, state) do
    {result, state} = do_compact(state)
    reply(result, state)
  end

  def handle_call(:stats, _from, state) do
    stats = %{
      id: state.id,
      last_seq: state.last_seq,
      since_compact: state.since_compact,
      subscribers: map_size(state.subscribers),
      peers: length(peers(state))
    }

    reply(stats, state)
  end

  @impl true
  def handle_info({:lorax_event, id, event}, %{event_sub: %{id: id}} = state) do
    for {pid, _} <- state.subscribers, do: send(pid, {:lorax, state.id, event})
    {:noreply, state}
  end

  def handle_info({:DOWN, ref, :process, pid, _reason}, state) do
    case state.subscribers do
      %{^pid => ^ref} -> {:noreply, %{state | subscribers: Map.delete(state.subscribers, pid)}}
      _ -> {:noreply, state}
    end
  end

  def handle_info(:idle, state) do
    if map_size(state.subscribers) == 0 do
      {:stop, :normal, state}
    else
      {:noreply, reset_idle(state)}
    end
  end

  def handle_info({:lorax_sync, :update, id, update}, %{id: id} = state) do
    :telemetry.execute(
      [:lorax, :sync, :update_received],
      %{bytes: byte_size(update)},
      %{instance: state.instance, doc_id: id}
    )

    {result, state} = import_update(state, update, "lorax:sync", false, false)

    case result do
      {:ok, %{pending: pending}} when pending not in [nil, []] -> announce(state, peers(state))
      _ -> :ok
    end

    {:noreply, state}
  end

  def handle_info({:lorax_sync, :vv, id, from, their_vv}, %{id: id} = state) do
    mine = Doc.oplog_vv(state.doc)

    if VersionVector.compare(mine, their_vv) in [:gt, :concurrent] do
      case Doc.export(state.doc, {:updates, their_vv}) do
        {:ok, update} -> send(from, {:lorax_sync, :update, id, update})
        {:error, _} -> :ok
      end
    end

    if VersionVector.compare(mine, their_vv) in [:lt, :concurrent] do
      send(from, {:lorax_sync, :vv, id, self(), mine})
    end

    {:noreply, state}
  end

  def handle_info(:anti_entropy, state) do
    announce(state, peers(state))
    {:noreply, schedule_anti_entropy(state)}
  end

  def handle_info({ref, :join, _group, pids}, %{pg_ref: ref} = state) do
    announce(state, pids -- [self()])
    {:noreply, state}
  end

  def handle_info({ref, :leave, _group, _pids}, %{pg_ref: ref} = state), do: {:noreply, state}

  def handle_info({:EXIT, _pid, reason}, state) when reason in [:normal, :shutdown] do
    {:noreply, state}
  end

  def handle_info({:EXIT, _pid, reason}, state), do: {:stop, reason, state}

  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, %{doc: nil}), do: :ok

  def terminate(reason, state) do
    if state.since_compact > 0 and graceful?(reason), do: do_compact(state)
    :ok
  end

  defp graceful?(:normal), do: true
  defp graceful?(:shutdown), do: true
  defp graceful?({:shutdown, _}), do: true
  defp graceful?(_), do: false

  ## Internals

  # Returns the document to its last stored state after a failed edit, in the same process.
  defp rollback(failure, state) do
    Lorax.Events.unsubscribe(state.event_sub)
    peer_id = Doc.peer_id(state.doc)
    settings = state.settings

    case load(%{state | settings: Map.put(settings, :peer_id, peer_id)}) do
      {:ok, restored} ->
        reply(failure, %{restored | settings: settings})

      {:error, reason} ->
        {:stop, {:shutdown, {:rollback_failed, reason}}, failure, state}
    end
  end

  defp reply(result, state), do: {:reply, result, reset_idle(state)}

  # Appends what changed since `before` to the storage and shares it.
  defp capture(state, before) do
    if Doc.oplog_vv(state.doc) == before do
      state
    else
      update = Doc.export!(state.doc, {:updates, before})
      state = persist(state, update)
      broadcast(state, update)
      state
    end
  end

  # Imports from outside the process (a client, another copy). Persisted as received.
  defp import_update(state, update, origin, broadcast?, _external?) do
    before = Doc.oplog_vv(state.doc)
    blobs = List.wrap(update)
    import_opts = if origin, do: [origin: origin], else: []

    result =
      case update do
        list when is_list(list) -> Doc.import_batch(state.doc, list)
        bin -> Doc.import(state.doc, bin, import_opts)
      end

    case result do
      {:ok, status} = ok ->
        changed? = Doc.oplog_vv(state.doc) != before or status.pending not in [nil, []]

        if changed? do
          state = Enum.reduce(blobs, state, &persist(&2, &1))
          if broadcast?, do: Enum.each(blobs, &broadcast(state, &1))
          {ok, state}
        else
          {ok, state}
        end

      {:error, _} = error ->
        {error, state}
    end
  end

  defp persist(state, update) do
    {mod, st} = state.storage

    case mod.append_update(st, state.id, update, durability: state.settings.durability) do
      {:ok, seq} ->
        :telemetry.execute(
          [:lorax, :storage, :append],
          %{bytes: byte_size(update)},
          %{instance: state.instance, doc_id: state.id, seq: seq}
        )

        state = %{state | last_seq: seq, since_compact: state.since_compact + 1}
        maybe_compact(state)

      {:error, reason} ->
        exit({:storage_error, reason})
    end
  end

  defp maybe_compact(%{since_compact: n, settings: %{compact_every: max}} = state)
       when n >= max do
    {_, state} = do_compact(state)
    state
  end

  defp maybe_compact(state), do: state

  defp do_compact(state) do
    {mod, st} = state.storage
    meta = %{instance: state.instance, doc_id: state.id}

    :telemetry.span([:lorax, :document, :compact], meta, fn ->
      result =
        with {:ok, snapshot} <- Doc.export(state.doc, :snapshot) do
          mod.compact(st, state.id, snapshot, state.last_seq,
            durability: state.settings.durability
          )
        end

      case result do
        :ok ->
          {{:ok, %{state | since_compact: 0}}, Map.put(meta, :result, :ok)}

        {:error, reason} ->
          Logger.warning("Lorax could not compact #{inspect(state.id)}: #{inspect(reason)}")
          {{{:error, reason}, state}, Map.put(meta, :result, :error)}
      end
    end)
    |> case do
      {:ok, state} -> {:ok, state}
      {{:error, _} = error, state} -> {error, state}
    end
  end

  defp reset_idle(state) do
    if state.idle_timer, do: Process.cancel_timer(state.idle_timer)

    case state.settings.idle_timeout do
      :infinity -> %{state | idle_timer: nil}
      ms -> %{state | idle_timer: Process.send_after(self(), :idle, ms)}
    end
  end

  ## Cluster

  defp group(state), do: {:lorax_doc, state.id}

  defp join_cluster(%{settings: %{cluster: false}} = state), do: state

  defp join_cluster(state) do
    :ok = :pg.join(state.scope, group(state), self())
    {ref, members} = :pg.monitor(state.scope, group(state))
    announce(state, members -- [self()])
    %{state | pg_ref: ref}
  end

  defp peers(%{settings: %{cluster: false}}), do: []
  defp peers(state), do: :pg.get_members(state.scope, group(state)) -- [self()]

  defp broadcast(state, update) do
    msg = {:lorax_sync, :update, state.id, update}
    for pid <- peers(state), do: send(pid, msg)
    :ok
  end

  defp announce(_state, []), do: :ok

  defp announce(state, pids) do
    msg = {:lorax_sync, :vv, state.id, self(), Doc.oplog_vv(state.doc)}
    for pid <- pids, do: send(pid, msg)
    :ok
  end

  defp schedule_anti_entropy(state) do
    case state.settings do
      %{cluster: false} ->
        state

      %{sync_interval: :infinity} ->
        state

      %{sync_interval: ms} ->
        %{state | anti_entropy_timer: Process.send_after(self(), :anti_entropy, ms)}
    end
  end
end
