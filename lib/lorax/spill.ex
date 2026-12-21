defmodule Lorax.Spill do
  @moduledoc """
  Housekeeping for the files a document spills to disk.

  A document whose memory budget names a `:spill_dir` stores compacted tables in files called
  `loro-kv-<os pid>-<n>.sst`, created with mode `0600`. A file is deleted when the document's
  native memory is freed, which happens when the BEAM garbage-collects the last handle to it.
  If the operating system process is killed instead, its files stay behind. Spill files are
  scratch space, not storage: they cannot be reopened, so persist documents with
  `Lorax.Doc.export/2`. See [How to bound memory and spill to disk](bound_memory_and_spill_to_disk.md) and
  [Scheduling and concurrency](scheduling_and_concurrency.md).

  The functions here find and remove such leftovers. The `:lorax` application calls
  `clean_orphans/1` for the configured directory when it starts, unless
  `spill: [clean_orphans_on_start: false]` is set.
  """

  alias Lorax.Config

  @pattern ~r/\Aloro-kv-(\d+)-\d+\.sst\z/

  @doc """
  Lists the spill files in `dir`, as absolute paths, sorted.

  Returns `[]` if `dir` does not exist. Files of every OS process are included, live or not.

      iex> Lorax.Spill.files("/nonexistent/lorax-spill")
      []
  """
  @spec files(Path.t()) :: [Path.t()]
  def files(dir) do
    case File.ls(dir) do
      {:ok, names} ->
        for name <- names, Regex.match?(@pattern, name), do: Path.join(dir, name)

      {:error, _} ->
        []
    end
    |> Enum.sort()
  end

  @doc """
  Deletes the spill files in `dir` that belong to OS processes other than this one and no longer
  running, and returns their paths.

  Only files named `loro-kv-<pid>-<n>.sst` are considered; everything else in the directory
  is left alone. Files of this process are never touched, and neither are files whose process
  is still alive, so two nodes can share a directory. Where liveness cannot be determined
  (Windows), a file of another process is treated as an orphan.

  Returns `{:error, reason}` if the directory cannot be read for a reason other than not
  existing.

      iex> Lorax.Spill.clean_orphans("/nonexistent/lorax-spill")
      {:ok, []}
  """
  @spec clean_orphans(Path.t()) :: {:ok, [Path.t()]} | {:error, File.posix()}
  def clean_orphans(dir) do
    case File.ls(dir) do
      {:ok, names} ->
        own = List.to_string(:os.getpid())

        deleted =
          for name <- Enum.sort(names),
              [_, pid] <- [Regex.run(@pattern, name)],
              pid != own,
              not os_process_alive?(pid),
              path = Path.join(dir, name),
              File.rm(path) == :ok,
              do: path

        {:ok, deleted}

      {:error, :enoent} ->
        {:ok, []}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc false
  # Looks for a failed spill write of `doc` and reports it, according to the configuration.
  @spec check(Lorax.Doc.t()) :: :ok
  def check(%Lorax.Doc{ref: ref} = doc) do
    if Config.spill_option(:check_errors) == :after_write do
      case Lorax.Native.doc_check_spill(ref) do
        nil -> :ok
        message -> report(doc, message)
      end
    else
      :ok
    end
  end

  defp report(doc, message) do
    :telemetry.execute([:lorax, :spill, :error], %{}, %{doc: doc, message: message})

    if Config.spill_option(:log_errors) do
      require Logger
      Logger.warning("Lorax could not write a spill file; the data stays in memory: #{message}")
    end

    :ok
  end

  defp os_process_alive?(pid) do
    case :os.type() do
      {:win32, _} -> false
      _ -> File.exists?("/proc/#{pid}") or kill_zero?(pid)
    end
  end

  defp kill_zero?(pid) do
    if File.dir?("/proc") do
      false
    else
      case System.cmd("kill", ["-0", pid], stderr_to_stdout: true) do
        {_, 0} -> true
        _ -> false
      end
    end
  rescue
    _ -> false
  end
end
