defmodule Lorax.Storage.Memory do
  @moduledoc """
  A `Lorax.Storage` that keeps everything in an ETS table.

  This is the default storage. It needs no setup and is the right choice for tests, scratch
  documents and caches. Its contents survive the restart of a `Lorax.Document` (so a crashed
  document reloads), but not the restart of the Lorax instance or of the node.

  The table is public, named after the instance and owned by a small process started by the
  instance supervisor. The `:durability` write option is ignored.

  ## Options

  There are none; `:instance` is added by Lorax.
  """

  @behaviour Lorax.Storage

  @impl true
  def child_spec(opts) do
    table = table(opts)

    Lorax.Storage.Owner.child_spec(
      id: __MODULE__,
      setup: fn ->
        {:ok,
         :ets.new(table, [
           :ordered_set,
           :public,
           :named_table,
           read_concurrency: true,
           write_concurrency: true
         ])}
      end
    )
  end

  @impl true
  def init(opts), do: {:ok, %{table: table(opts)}}

  # The updates are read before the snapshot. A concurrent compaction inserts the snapshot
  # first and deletes the updates second, so this order can only yield a snapshot that
  # covers more than the updates that come with it, which importing tolerates.
  @impl true
  def load(%{table: t}, id) do
    updates = :ets.select(t, [{{{:update, id, :"$1"}, :"$2"}, [], [{{:"$1", :"$2"}}]}])

    snapshot =
      case :ets.lookup(t, {:snapshot, id}) do
        [{_, _covered, bytes}] -> bytes
        [] -> nil
      end

    {:ok,
     %{snapshot: snapshot, updates: Enum.map(updates, &elem(&1, 1)), last_seq: last_seq(t, id)}}
  end

  @impl true
  def append_update(%{table: t}, id, update, _opts) do
    seq = :ets.update_counter(t, {:seq, id}, 1, {{:seq, id}, 0})
    :ets.insert(t, {{:update, id, seq}, update})
    {:ok, seq}
  end

  @impl true
  def compact(%{table: t}, id, snapshot, covered, _opts) do
    covered = if covered == :all, do: last_seq(t, id), else: covered
    :ets.insert(t, {{:snapshot, id}, covered, snapshot})
    :ets.select_delete(t, [{{{:update, id, :"$1"}, :_}, [{:"=<", :"$1", covered}], [true]}])
    :ok
  end

  @impl true
  def delete(%{table: t}, id) do
    :ets.delete(t, {:snapshot, id})
    :ets.delete(t, {:seq, id})
    :ets.select_delete(t, [{{{:update, id, :_}, :_}, [], [true]}])
    :ok
  end

  @impl true
  def list(%{table: t}) do
    ids =
      :ets.select(t, [
        {{{:seq, :"$1"}, :_}, [], [:"$1"]},
        {{{:snapshot, :"$1"}, :_, :_}, [], [:"$1"]}
      ])

    {:ok, Enum.uniq(ids)}
  end

  defp last_seq(t, id) do
    case :ets.lookup(t, {:seq, id}) do
      [{_, n}] -> n
      [] -> 0
    end
  end

  defp table(opts), do: Module.concat(Keyword.fetch!(opts, :instance), "StorageMemory")
end
