defmodule Lorax.Storage.RocksDB do
  @moduledoc """
  A `Lorax.Storage` backed by [RocksDB](https://rocksdb.org), through the
  [erlang-rocksdb](https://github.com/Enma-Studios/erlang-rocksdb) bindings.

  Document updates are many, small and short-lived: each one is appended, and soon after
  folded into a snapshot and deleted. That is the workload of a log-structured merge tree, and
  RocksDB handles it with sequential writes, background compaction and compression. See
  [How to persist documents with RocksDB](persist_documents_with_rocksdb.md) for setup and
  [Processes, storage and sync](processes_storage_and_sync.md) for the design.

  ## Options

    * `:path` (required) - the database directory. It is created if missing. Give each
      instance its own; a RocksDB database can be opened by one process at a time.
    * `:compression` - `:auto` (the default), `:lz4`, `:snappy`, `:zstd`, `:zlib` or `:none`.
      `:auto` uses LZ4 for the levels that churn and Zstandard for the bottommost one, falling
      back to whatever the build supports.
    * `:write_buffer_size` - bytes of memtable per column family before it is flushed. The
      default is 64 MiB.
    * `:db_options` - RocksDB database options, merged over the defaults (see
      `:rocksdb.open/3`).
    * `:cf_options` - RocksDB column family options, merged over the defaults and applied to
      both column families.

  `durability: :sync` makes a write wait for the write-ahead log to reach the disk (the
  RocksDB `sync` write option). `:buffered` returns once the write is in the log buffer of the
  operating system, which survives a crash of the VM but not a power loss.

  ## Layout

  There is one database per instance, with two column families besides the default one.

    * `snapshots` maps a document id to `<<covered::64, snapshot::binary>>`.
    * `updates` maps `<<byte_size(id)::16, id::binary, seq::64>>` (big-endian) to the update.
      The updates of a document are contiguous and in sequence order, so loading is a range
      scan and compaction a range delete.

  The next sequence number of each document is kept in an ETS table so that appending never
  reads the database; the table is filled when a document is first loaded or appended to.
  """

  @behaviour Lorax.Storage

  @max_seq 0xFFFFFFFFFFFFFFFF
  @max_id 0xFFFF

  @schema [
    path: [type: :string, required: true],
    compression: [
      type: {:in, [:auto, :lz4, :snappy, :zstd, :zlib, :none]},
      default: :auto
    ],
    write_buffer_size: [type: :pos_integer, default: 64 * 1024 * 1024],
    db_options: [type: :keyword_list, default: []],
    cf_options: [type: :keyword_list, default: []],
    instance: [type: :atom, required: true]
  ]

  @impl true
  def child_spec(opts) do
    opts = NimbleOptions.validate!(opts, @schema)
    instance = opts[:instance]

    Lorax.Storage.Owner.child_spec(
      id: __MODULE__,
      setup: fn -> open(opts) end,
      publish: &:persistent_term.put({__MODULE__, instance}, &1),
      cleanup: fn state ->
        :persistent_term.erase({__MODULE__, instance})
        :rocksdb.close(state.db)
      end
    )
  end

  @impl true
  def init(opts) do
    case :persistent_term.get({__MODULE__, Keyword.fetch!(opts, :instance)}, nil) do
      nil -> {:error, :rocksdb_not_started}
      state -> {:ok, state}
    end
  end

  @impl true
  def load(state, id) do
    with :ok <- check_id(id),
         {:ok, updates} <- scan(state, id),
         {:ok, snapshot} <- get_snapshot(state, id) do
      {covered, snap} = snapshot || {0, nil}
      last = Enum.reduce(updates, covered, fn {seq, _}, m -> max(seq, m) end)
      :ets.insert_new(state.counters, {id, last})
      {:ok, %{snapshot: snap, updates: Enum.map(updates, &elem(&1, 1)), last_seq: last}}
    end
  end

  @impl true
  def append_update(state, id, update, opts) do
    with :ok <- check_id(id),
         {:ok, _} <- ensure_counter(state, id) do
      seq = :ets.update_counter(state.counters, id, 1)

      case :rocksdb.put(state.db, state.updates, key(id, seq), update, write_opts(opts)) do
        :ok -> {:ok, seq}
        {:error, _} = error -> error
      end
    end
  end

  @impl true
  def compact(state, id, snapshot, covered, opts) do
    with :ok <- check_id(id),
         {:ok, last} <- ensure_counter(state, id) do
      covered = if covered == :all, do: last, else: min(covered, last)
      {:ok, batch} = :rocksdb.batch()

      try do
        :ok = :rocksdb.batch_put(batch, state.snapshots, id, <<covered::64, snapshot::binary>>)

        :ok =
          :rocksdb.batch_delete_range(
            batch,
            state.updates,
            key(id, 0),
            key(id, covered + 1)
          )

        :rocksdb.write_batch(state.db, batch, write_opts(opts))
      after
        :rocksdb.release_batch(batch)
      end
    end
  end

  @impl true
  def delete(state, id) do
    with :ok <- check_id(id) do
      {:ok, batch} = :rocksdb.batch()

      try do
        :ok = :rocksdb.batch_delete(batch, state.snapshots, id)
        :ok = :rocksdb.batch_delete_range(batch, state.updates, key(id, 0), key(id, @max_seq))
        result = :rocksdb.write_batch(state.db, batch, [])
        :ets.delete(state.counters, id)
        result
      after
        :rocksdb.release_batch(batch)
      end
    end
  end

  @impl true
  def list(state) do
    with {:ok, from_snapshots} <- keys(state, state.snapshots, fn k, acc -> [k | acc] end),
         {:ok, from_updates} <- update_ids(state) do
      {:ok, Enum.uniq(from_snapshots ++ from_updates)}
    end
  end

  # Opening

  defp open(opts) do
    path = Path.expand(opts[:path])

    with :ok <- File.mkdir_p(path) do
      cf = cf_options(opts)

      db_opts =
        Keyword.merge(
          [create_if_missing: true, create_missing_column_families: true],
          opts[:db_options]
        )

      descriptors = [{~c"default", []}, {~c"snapshots", cf}, {~c"updates", cf}]

      case :rocksdb.open(String.to_charlist(path), db_opts, descriptors) do
        {:ok, db, [_default, snapshots, updates]} ->
          counters = :ets.new(:lorax_rocksdb_counters, [:set, :public, write_concurrency: true])
          {:ok, %{db: db, snapshots: snapshots, updates: updates, counters: counters}}

        {:error, reason} ->
          {:error, {:rocksdb_open_failed, reason}}
      end
    end
  end

  defp cf_options(opts) do
    supported = :rocksdb.supported_compressions()

    compression =
      case opts[:compression] do
        :auto ->
          [
            compression: Enum.find([:lz4, :snappy], :none, &(&1 in supported)),
            bottommost_compression: Enum.find([:zstd, :lz4, :snappy], :none, &(&1 in supported))
          ]

        kind ->
          [compression: kind]
      end

    Keyword.merge(
      [write_buffer_size: opts[:write_buffer_size]] ++ compression,
      opts[:cf_options]
    )
  end

  # Keys

  defp check_id(id) when is_binary(id) and byte_size(id) <= @max_id, do: :ok
  defp check_id(_id), do: {:error, :invalid_doc_id}

  defp key(id, seq), do: <<byte_size(id)::16, id::binary, seq::64>>

  defp write_opts(opts), do: [sync: opts[:durability] == :sync]

  # Reads

  defp scan(state, id) do
    lower = key(id, 0)

    with {:ok, it} <-
           :rocksdb.iterator(state.db, state.updates, iterate_upper_bound: key(id, @max_seq)) do
      try do
        {:ok, collect(it, :rocksdb.iterator_move(it, {:seek, lower}), [])}
      after
        :rocksdb.iterator_close(it)
      end
    end
  end

  defp collect(it, {:ok, k, v}, acc) do
    seq = :binary.decode_unsigned(binary_part(k, byte_size(k) - 8, 8))
    collect(it, :rocksdb.iterator_move(it, :next), [{seq, v} | acc])
  end

  defp collect(_it, _done, acc), do: Enum.reverse(acc)

  defp get_snapshot(state, id) do
    case :rocksdb.get(state.db, state.snapshots, id, []) do
      {:ok, <<covered::64, snapshot::binary>>} -> {:ok, {covered, snapshot}}
      :not_found -> {:ok, nil}
      {:error, _} = error -> error
    end
  end

  defp ensure_counter(state, id) do
    case :ets.lookup(state.counters, id) do
      [{_, n}] ->
        {:ok, n}

      [] ->
        with {:ok, snapshot} <- get_snapshot(state, id),
             {:ok, updates} <- scan(state, id) do
          last = Enum.reduce(updates, elem(snapshot || {0, nil}, 0), &max(elem(&1, 0), &2))
          :ets.insert_new(state.counters, {id, last})
          {:ok, last}
        end
    end
  end

  defp keys(state, cf, fun) do
    with {:ok, it} <- :rocksdb.iterator(state.db, cf, []) do
      try do
        {:ok, walk(it, :rocksdb.iterator_move(it, :first), fun, [])}
      after
        :rocksdb.iterator_close(it)
      end
    end
  end

  defp walk(it, {:ok, k, _v}, fun, acc),
    do: walk(it, :rocksdb.iterator_move(it, :next), fun, fun.(k, acc))

  defp walk(_it, _done, _fun, acc), do: acc

  defp update_ids(state) do
    with {:ok, it} <- :rocksdb.iterator(state.db, state.updates, []) do
      try do
        {:ok, hop(it, :rocksdb.iterator_move(it, :first), [])}
      after
        :rocksdb.iterator_close(it)
      end
    end
  end

  # Jumps from document to document: the id is in the key, and the first key past all the
  # updates of one id is that prefix followed by a byte.
  defp hop(it, {:ok, <<size::16, id::binary-size(size), _seq::64>>, _v}, acc) do
    next = :rocksdb.iterator_move(it, {:seek, <<size::16, id::binary, @max_seq::64, 0>>})
    hop(it, next, [id | acc])
  end

  defp hop(_it, _done, acc), do: acc
end
