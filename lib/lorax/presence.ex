defmodule Lorax.Presence do
  @moduledoc """
  Ephemeral shared state for a topic: who is online, where their cursors are, what they are
  typing.

  A presence server wraps a `Lorax.EphemeralStore` in a process. There is one server per
  `{instance, topic}`, started with `open/3`, and every entry is a key, which is a string, with
  a value that is any JSON-like term. Entries are not persisted. An entry that is not refreshed
  within the timeout expires, which is how presence heals after a crash or a lost connection.

      {:ok, room} = Lorax.Presence.open(MyApp.Lorax, "room:lobby")
      :ok = Lorax.Presence.subscribe(room)

      Lorax.Presence.put(room, "alice", %{"cursor" => 12}, owner: self())
      Lorax.Presence.list(room)
      #=> %{"alice" => %{"cursor" => 12}}

  ## Owners

  `put/4` with `owner: pid` ties the entry to a process. The server monitors the owner and
  deletes the entry as soon as it exits. While the owner lives the server also refreshes the
  entry, so it does not expire however long the timeout is. This is the usual way to track
  connections: the owner is the channel or LiveView process of the user.

  ## Sync

  Servers of the same topic in instances that share a `:pg` scope (see `Lorax.Supervisor`)
  exchange their changes. A new server asks the others for their state. Entries expire on each
  node by themselves, so a node that disappears takes its entries with it after the timeout.

  ## Messages

  After `subscribe/2` the process receives
  `{:lorax_presence, topic, %{added: keys, updated: keys, removed: keys}}` whenever entries
  change, whether through this server or through a remote one. The lists hold keys; read the
  values with `get/2` or `list/1`.

  ## Options of `open/3`

  #{NimbleOptions.docs(Lorax.Presence.Options.schema())}
  """

  use GenServer, restart: :transient

  alias Lorax.EphemeralStore

  @call_timeout 5_000

  @typedoc "A presence server."
  @type server :: GenServer.server()

  defstruct [
    :instance,
    :topic,
    :store,
    :scope,
    :timeout,
    :sweep_interval,
    :cluster,
    :sweep_timer,
    :refresh_timer,
    :pg_ref,
    subscribers: %{},
    owned: %{},
    owner_refs: %{}
  ]

  ## Client

  @doc """
  Finds the presence server of `topic` in `instance`, starting it if needed, and returns its
  pid. Options apply only to the call that starts the server.
  """
  @spec open(Lorax.instance(), String.t(), keyword()) :: {:ok, pid()} | {:error, term()}
  def open(instance, topic, opts \\ []) when is_atom(instance) and is_binary(topic) do
    info = Lorax.Instance.fetch!(instance)

    case whereis(instance, topic) do
      nil ->
        args = {instance, topic, Lorax.Presence.Options.resolve!(info, opts)}

        spec = %{
          id: topic,
          start: {__MODULE__, :start_link, [args]},
          restart: :transient
        }

        case DynamicSupervisor.start_child(Lorax.Instance.presence_supervisor(instance), spec) do
          {:ok, pid} -> {:ok, pid}
          {:error, {:already_started, pid}} -> {:ok, pid}
          {:error, _} = error -> error
        end

      pid ->
        {:ok, pid}
    end
  end

  @doc "Returns the pid of the server of `topic`, or `nil`."
  @spec whereis(Lorax.instance(), String.t()) :: pid() | nil
  def whereis(instance, topic) do
    case Registry.lookup(Lorax.Instance.presence_registry(instance), topic) do
      [{pid, _}] -> if Process.alive?(pid), do: pid
      [] -> nil
    end
  end

  @doc "Stops the server of `topic`, dropping its entries. Other copies keep theirs."
  @spec close(Lorax.instance(), String.t()) :: :ok
  def close(instance, topic) do
    case whereis(instance, topic) do
      nil -> :ok
      pid -> GenServer.stop(pid, :normal)
    end
  catch
    :exit, {:noproc, _} -> :ok
  end

  @doc false
  def start_link({instance, topic, opts}) do
    name = {:via, Registry, {Lorax.Instance.presence_registry(instance), topic}}
    GenServer.start_link(__MODULE__, {instance, topic, opts}, name: name)
  end

  @doc """
  Sets the entry `key` to `value`, and shares it with the other servers of the topic.

  Options:

    * `:owner` - a pid. The entry is deleted when it exits, and refreshed while it lives.
  """
  @spec put(server(), String.t(), term(), keyword()) :: :ok | {:error, Lorax.Error.t()}
  def put(server, key, value, opts \\ []) when is_binary(key),
    do: GenServer.call(server, {:put, key, value, opts[:owner]}, @call_timeout)

  @doc "Returns the value of an entry, or `nil`."
  @spec get(server(), String.t()) :: term()
  def get(server, key) when is_binary(key), do: GenServer.call(server, {:get, key}, @call_timeout)

  @doc "Returns all entries as a map of `%{key => value}`."
  @spec list(server()) :: %{String.t() => term()}
  def list(server), do: GenServer.call(server, :list, @call_timeout)

  @doc "Deletes an entry and shares the deletion. Deleting an absent key succeeds."
  @spec delete(server(), String.t()) :: :ok
  def delete(server, key) when is_binary(key),
    do: GenServer.call(server, {:delete, key}, @call_timeout)

  @doc "Subscribes `pid` (the caller by default) to changes. See the module documentation."
  @spec subscribe(server(), pid()) :: :ok
  def subscribe(server, pid \\ self()) when is_pid(pid),
    do: GenServer.call(server, {:subscribe, pid}, @call_timeout)

  @doc "Removes the subscription of `pid` (the caller by default)."
  @spec unsubscribe(server(), pid()) :: :ok
  def unsubscribe(server, pid \\ self()) when is_pid(pid),
    do: GenServer.call(server, {:unsubscribe, pid}, @call_timeout)

  @doc """
  Removes expired entries now, instead of waiting for the next periodic sweep.
  """
  @spec sweep(server()) :: :ok
  def sweep(server), do: GenServer.call(server, :sweep, @call_timeout)

  ## Server

  @impl true
  def init({instance, topic, opts}) do
    info = Lorax.Instance.fetch!(instance)
    opts = Map.new(opts)
    store = EphemeralStore.new(opts.timeout)
    {:ok, _} = EphemeralStore.subscribe(store, self())
    {:ok, _} = EphemeralStore.subscribe_local_update(store, self())

    state = %__MODULE__{
      instance: instance,
      topic: topic,
      store: store,
      scope: info.scope,
      timeout: opts.timeout,
      sweep_interval: opts.sweep_interval,
      cluster: opts.cluster
    }

    {:ok, state |> schedule_sweep() |> join()}
  end

  @impl true
  def handle_call({:put, key, value, owner}, _from, state) do
    case EphemeralStore.set(state.store, key, value) do
      :ok -> {:reply, :ok, track(state, key, owner)}
      {:error, _} = error -> {:reply, error, state}
    end
  end

  def handle_call({:get, key}, _from, state),
    do: {:reply, EphemeralStore.get(state.store, key), state}

  def handle_call(:list, _from, state),
    do: {:reply, EphemeralStore.get_all_states(state.store), state}

  def handle_call({:delete, key}, _from, state) do
    :ok = EphemeralStore.delete(state.store, key)
    {:reply, :ok, untrack(state, key)}
  end

  def handle_call({:subscribe, pid}, _from, state) do
    subscribers = Map.put_new_lazy(state.subscribers, pid, fn -> Process.monitor(pid) end)
    {:reply, :ok, %{state | subscribers: subscribers}}
  end

  def handle_call({:unsubscribe, pid}, _from, state) do
    case Map.pop(state.subscribers, pid) do
      {nil, _} ->
        {:reply, :ok, state}

      {ref, subscribers} ->
        Process.demonitor(ref, [:flush])
        {:reply, :ok, %{state | subscribers: subscribers}}
    end
  end

  def handle_call(:sweep, _from, state) do
    :ok = EphemeralStore.remove_outdated(state.store)
    {:reply, :ok, state}
  end

  @impl true
  def handle_info({:lorax_ephemeral, _id, change}, state) do
    message =
      {:lorax_presence, state.topic, Map.take(change, [:added, :updated, :removed])}

    for {pid, _} <- state.subscribers, do: send(pid, message)

    removed = Map.get(change, :removed, [])
    {:noreply, Enum.reduce(removed, state, &untrack(&2, &1))}
  end

  def handle_info({:lorax_ephemeral_update, _id, update}, state) do
    msg = {:lorax_presence_sync, :update, state.topic, update}
    for pid <- peers(state), do: send(pid, msg)
    {:noreply, state}
  end

  def handle_info({:lorax_presence_sync, :update, topic, update}, %{topic: topic} = state) do
    _ = EphemeralStore.apply(state.store, update)
    {:noreply, state}
  end

  def handle_info({:lorax_presence_sync, :hello, topic, from}, %{topic: topic} = state) do
    send(from, {:lorax_presence_sync, :update, topic, EphemeralStore.encode_all(state.store)})
    {:noreply, state}
  end

  def handle_info({ref, :join, _group, pids}, %{pg_ref: ref} = state) do
    snapshot = EphemeralStore.encode_all(state.store)

    for pid <- pids,
        pid != self(),
        do: send(pid, {:lorax_presence_sync, :update, state.topic, snapshot})

    {:noreply, state}
  end

  def handle_info({ref, :leave, _group, _pids}, %{pg_ref: ref} = state), do: {:noreply, state}

  def handle_info(:sweep, state) do
    :ok = EphemeralStore.remove_outdated(state.store)
    {:noreply, schedule_sweep(state)}
  end

  def handle_info(:refresh, state) do
    for {key, _} <- state.owned do
      case EphemeralStore.get(state.store, key) do
        nil -> :ok
        value -> EphemeralStore.set(state.store, key, value)
      end
    end

    {:noreply, schedule_refresh(%{state | refresh_timer: nil})}
  end

  def handle_info({:DOWN, ref, :process, pid, _reason}, state) do
    cond do
      Map.get(state.subscribers, pid) == ref ->
        {:noreply, %{state | subscribers: Map.delete(state.subscribers, pid)}}

      Map.has_key?(state.owner_refs, ref) ->
        key = Map.fetch!(state.owner_refs, ref)
        :ok = EphemeralStore.delete(state.store, key)
        {:noreply, untrack(state, key)}

      true ->
        {:noreply, state}
    end
  end

  def handle_info(_other, state), do: {:noreply, state}

  ## Internals

  defp track(state, key, nil), do: untrack(state, key)

  defp track(state, key, owner) when is_pid(owner) do
    state = untrack(state, key)
    ref = Process.monitor(owner)

    %{
      state
      | owned: Map.put(state.owned, key, ref),
        owner_refs: Map.put(state.owner_refs, ref, key)
    }
    |> schedule_refresh()
  end

  defp untrack(state, key) do
    case Map.pop(state.owned, key) do
      {nil, _} ->
        state

      {ref, owned} ->
        Process.demonitor(ref, [:flush])
        %{state | owned: owned, owner_refs: Map.delete(state.owner_refs, ref)}
    end
  end

  defp schedule_sweep(%{sweep_interval: :infinity} = state), do: state

  defp schedule_sweep(state) do
    %{state | sweep_timer: Process.send_after(self(), :sweep, state.sweep_interval)}
  end

  defp schedule_refresh(%{refresh_timer: nil, owned: owned} = state) when map_size(owned) > 0 do
    interval = max(div(state.timeout, 3), 10)
    %{state | refresh_timer: Process.send_after(self(), :refresh, interval)}
  end

  defp schedule_refresh(state), do: state

  defp group(state), do: {:lorax_presence, state.topic}

  defp join(%{cluster: false} = state), do: state

  defp join(state) do
    :ok = :pg.join(state.scope, group(state), self())
    {ref, members} = :pg.monitor(state.scope, group(state))
    hello = {:lorax_presence_sync, :hello, state.topic, self()}
    for pid <- members, pid != self(), do: send(pid, hello)
    %{state | pg_ref: ref}
  end

  defp peers(%{cluster: false}), do: []
  defp peers(state), do: :pg.get_members(state.scope, group(state)) -- [self()]
end
