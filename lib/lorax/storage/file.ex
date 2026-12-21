defmodule Lorax.Storage.File do
  @moduledoc """
  A `Lorax.Storage` that keeps one snapshot file and one update log per document in a
  directory.

  It needs no dependency and is a good fit for a single node with modest traffic. For many
  documents with a high rate of small updates prefer `Lorax.Storage.RocksDB`.

  Document ids are limited to 180 bytes so that the file names fit in 255 characters; longer
  ones fail with `{:error, :invalid_doc_id}`.

  ## Options

    * `:dir` (required) - the directory. It is created if missing. Give each instance its own.

  ## Layout

  For a document id the name `<name>` is an underscore followed by the id encoded with
  `Base.url_encode64/2` without padding, so any binary is a safe file name.

    * `<name>.snap` - the snapshot. The header is the magic `"LXS1"`, the covered sequence
      number (64 bits) and the CRC-32 of the payload (32 bits), followed by the payload. It is
      written to a temporary file and renamed into place.
    * `<name>.log` - the update log, a sequence of frames. A frame is the payload length (32
      bits), the CRC-32 of the sequence number and the payload (32 bits), the sequence number
      (64 bits) and the payload. All integers are big-endian.

  A crash in the middle of an append leaves a torn frame at the end of the log. `load/2`
  stops at the first frame that is short or fails its checksum and truncates the file there.
  An unreadable snapshot is reported as `{:error, :corrupt_snapshot}`; it is never silently
  dropped.

  `durability: :sync` calls `:file.sync/1` after each write, and the directory is synced after
  a rename. Appends and compactions of one document are serialized with a lock local to the
  node, so two Lorax instances on one node may share a directory but two nodes may not.
  """

  @behaviour Lorax.Storage

  @magic "LXS1"

  @impl true
  def child_spec(opts) do
    counters = counters(opts)

    Lorax.Storage.Owner.child_spec(
      id: __MODULE__,
      setup: fn ->
        {:ok, :ets.new(counters, [:set, :public, :named_table, write_concurrency: true])}
      end
    )
  end

  @impl true
  def init(opts) do
    dir = opts |> Keyword.fetch!(:dir) |> Path.expand()

    with :ok <- File.mkdir_p(dir) do
      {:ok, %{dir: dir, counters: counters(opts)}}
    end
  end

  @impl true
  def load(state, id) do
    locked(state, id, fn ->
      with {:ok, snap} <- read_snapshot(state, id),
           {:ok, frames} <- read_log(state, id, true) do
        {covered, snapshot} = snap || {0, nil}
        frames = frames |> Enum.filter(fn {seq, _} -> seq > covered end) |> Enum.sort()
        last = frames |> List.last() |> then(&if(&1, do: elem(&1, 0), else: covered))
        {:ok, %{snapshot: snapshot, updates: Enum.map(frames, &elem(&1, 1)), last_seq: last}}
      end
    end)
  end

  @impl true
  def append_update(state, id, update, opts) do
    with :ok <- check_id(id) do
      do_append(state, id, update, opts)
    end
  end

  defp do_append(state, id, update, opts) do
    locked(state, id, fn ->
      with {:ok, seq} <- next_seq(state, id) do
        frame = frame(seq, update)

        with :ok <- write(log_path(state, id), frame, [:append], opts) do
          {:ok, seq}
        end
      end
    end)
  end

  @impl true
  def compact(state, id, snapshot, covered, opts) do
    locked(state, id, fn ->
      with {:ok, last} <- current_seq(state, id),
           covered = if(covered == :all, do: last, else: min(covered, last)),
           :ok <- write_snapshot(state, id, covered, snapshot, opts),
           {:ok, frames} <- read_log(state, id, false) do
        rest = for {seq, _} = f <- frames, seq > covered, do: f
        rewrite_log(state, id, rest, opts)
      end
    end)
  end

  @impl true
  def delete(state, id) do
    locked(state, id, fn ->
      :ets.delete(state.counters, id)

      Enum.reduce_while([snap_path(state, id), log_path(state, id)], :ok, fn path, :ok ->
        case File.rm(path) do
          ok when ok == :ok or ok == {:error, :enoent} -> {:cont, :ok}
          {:error, _} = error -> {:halt, error}
        end
      end)
    end)
  end

  @impl true
  def list(%{dir: dir}) do
    with {:ok, names} <- File.ls(dir) do
      ids =
        for name <- names,
            ext = Path.extname(name),
            ext in [".snap", ".log"],
            "_" <> encoded = Path.rootname(name),
            {:ok, id} <- [Base.url_decode64(encoded, padding: false)],
            uniq: true,
            do: id

      {:ok, ids}
    end
  end

  # Sequence numbers

  defp next_seq(state, id) do
    with {:ok, last} <- current_seq(state, id) do
      :ets.insert(state.counters, {id, last + 1})
      {:ok, last + 1}
    end
  end

  defp current_seq(state, id) do
    case :ets.lookup(state.counters, id) do
      [{_, n}] ->
        {:ok, n}

      [] ->
        with {:ok, snap} <- read_snapshot(state, id),
             {:ok, frames} <- read_log(state, id, true) do
          last = Enum.reduce(frames, elem(snap || {0, nil}, 0), fn {seq, _}, m -> max(seq, m) end)
          :ets.insert(state.counters, {id, last})
          {:ok, last}
        end
    end
  end

  # Files

  defp frame(seq, payload) do
    [<<byte_size(payload)::32, :erlang.crc32([<<seq::64>>, payload])::32, seq::64>>, payload]
  end

  defp write(path, data, modes, opts) do
    with {:ok, io} <- :file.open(path, [:raw, :binary, :write] ++ modes) do
      result =
        with :ok <- :file.write(io, data),
             :ok <- if(opts[:durability] == :sync, do: :file.sync(io), else: :ok) do
          :ok
        end

      :file.close(io)
      result
    end
  end

  defp write_snapshot(state, id, covered, snapshot, opts) do
    path = snap_path(state, id)
    tmp = path <> ".tmp"
    header = <<@magic, covered::64, :erlang.crc32(snapshot)::32>>

    with :ok <- write(tmp, [header, snapshot], [:truncate], opts),
         :ok <- File.rename(tmp, path) do
      sync_dir(state, opts)
    end
  end

  defp rewrite_log(state, id, frames, opts) do
    path = log_path(state, id)

    if frames == [] do
      case File.rm(path) do
        res when res == :ok or res == {:error, :enoent} -> sync_dir(state, opts)
        error -> error
      end
    else
      tmp = path <> ".tmp"
      data = for {seq, payload} <- frames, do: frame(seq, payload)

      with :ok <- write(tmp, data, [:truncate], opts),
           :ok <- File.rename(tmp, path) do
        sync_dir(state, opts)
      end
    end
  end

  defp sync_dir(state, opts) do
    if opts[:durability] == :sync do
      case :file.open(String.to_charlist(state.dir), [:read, :raw]) do
        {:ok, io} ->
          _ = :file.sync(io)
          :file.close(io)

        {:error, _} ->
          :ok
      end
    end

    :ok
  end

  defp read_snapshot(state, id) do
    case File.read(snap_path(state, id)) do
      {:ok, <<@magic, covered::64, crc::32, payload::binary>>} ->
        if :erlang.crc32(payload) == crc,
          do: {:ok, {covered, payload}},
          else: {:error, :corrupt_snapshot}

      {:ok, _} ->
        {:error, :corrupt_snapshot}

      {:error, :enoent} ->
        {:ok, nil}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Reads the frames of the log. With `repair?`, a torn tail is truncated away.
  defp read_log(state, id, repair?) do
    path = log_path(state, id)

    case File.read(path) do
      {:ok, data} ->
        {frames, valid} = parse(data, 0, [])

        if repair? and valid < byte_size(data) do
          with {:ok, io} <- :file.open(path, [:raw, :read, :write, :binary]) do
            _ = :file.position(io, valid)
            _ = :file.truncate(io)
            :file.close(io)
          end
        end

        {:ok, frames}

      {:error, :enoent} ->
        {:ok, []}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp parse(data, offset, acc) do
    case data do
      <<len::32, crc::32, seq::64, payload::binary-size(len), rest::binary>> ->
        if :erlang.crc32([<<seq::64>>, payload]) == crc do
          parse(rest, offset + 16 + len, [{seq, payload} | acc])
        else
          {Enum.reverse(acc), offset}
        end

      _ ->
        {Enum.reverse(acc), offset}
    end
  end

  # One writer per document at a time, node-wide.
  defp locked(state, id, fun) do
    key = {{__MODULE__, state.dir, id}, self()}
    :global.trans(key, fun, [node()], :infinity)
  end

  defp check_id(id) when is_binary(id) and byte_size(id) <= 180, do: :ok
  defp check_id(_id), do: {:error, :invalid_doc_id}

  defp name(id), do: "_" <> Base.url_encode64(id, padding: false)
  defp snap_path(state, id), do: Path.join(state.dir, name(id) <> ".snap")
  defp log_path(state, id), do: Path.join(state.dir, name(id) <> ".log")
  defp counters(opts), do: Module.concat(Keyword.fetch!(opts, :instance), "StorageFile")
end
