defmodule Lorax.Doc do
  @moduledoc """
  A Loro document: the root of a tree of CRDT containers.

  Functions that can fail return `{:ok, result}` or `{:error, %Lorax.Error{}}`; each has a
  `!` variant that returns the result directly or raises `Lorax.Error`.

  Binaries produced by `export/2` larger than 64 bytes reference Rust memory directly and are
  freed by the BEAM garbage collector. Binaries passed to `import/3` are read in place.
  """

  alias Lorax.Native

  defstruct [:ref]

  @type t :: %__MODULE__{ref: reference()}
  @type peer_id :: non_neg_integer()
  @type version_vector :: %{peer_id() => non_neg_integer()}
  @type frontiers :: [{peer_id(), integer()}]
  @type span :: {peer_id(), integer(), integer()}
  @type export_mode ::
          :snapshot
          | :updates
          | {:updates, version_vector()}
          | {:shallow_snapshot, frontiers()}
          | {:state_only, frontiers() | nil}
          | {:snapshot_at, frontiers()}
          | {:updates_in_range, [span()]}
  @type import_status :: %{success: [span()], pending: [span()] | nil}

  defimpl Inspect do
    def inspect(%{ref: ref}, _opts), do: "#Lorax.Doc<peer: #{Lorax.Native.doc_peer_id(ref)}>"
  end

  @doc """
  Creates an empty document. Pass `peer_id:` to choose the peer id (a u64); by default Loro
  generates a random one.
  """
  @spec new(keyword()) :: t()
  def new(opts \\ []) do
    case Native.doc_new(Keyword.get(opts, :peer_id)) do
      {:ok, ref} -> %__MODULE__{ref: ref}
      {:error, error} -> raise error
    end
  end

  @doc "Restores a document from a snapshot produced by `export(doc, :snapshot)`."
  @spec from_snapshot(binary()) :: {:ok, t()} | {:error, Lorax.Error.t()}
  def from_snapshot(bytes) when is_binary(bytes) do
    with {:ok, ref} <- Native.doc_from_snapshot(bytes), do: {:ok, %__MODULE__{ref: ref}}
  end

  @doc "Like `from_snapshot/1`, raising on failure."
  @spec from_snapshot!(binary()) :: t()
  def from_snapshot!(bytes), do: bang(from_snapshot(bytes))

  @doc """
  Imports updates or a snapshot into the document.

  Options: `origin:` a string reported to subscribers as the origin of the change.

  Returns the import status: `%{success: spans, pending: spans | nil}` where spans are
  `{peer_id, start_counter, end_counter}` tuples; `pending` lists changes waiting for missing
  dependencies.
  """
  @spec import(t(), binary(), keyword()) :: {:ok, import_status()} | {:error, Lorax.Error.t()}
  def import(%__MODULE__{ref: ref}, bytes, opts \\ []) when is_binary(bytes) do
    Native.doc_import(ref, bytes, Keyword.get(opts, :origin))
  end

  @doc "Like `import/3`, raising on failure."
  @spec import!(t(), binary(), keyword()) :: import_status()
  def import!(doc, bytes, opts \\ []), do: bang(import(doc, bytes, opts))

  @doc "Imports several blobs at once, resolving dependencies between them."
  @spec import_batch(t(), [binary()]) :: {:ok, import_status()} | {:error, Lorax.Error.t()}
  def import_batch(%__MODULE__{ref: ref}, blobs) when is_list(blobs) do
    Native.doc_import_batch(ref, blobs)
  end

  @doc "Like `import_batch/2`, raising on failure."
  @spec import_batch!(t(), [binary()]) :: import_status()
  def import_batch!(doc, blobs), do: bang(import_batch(doc, blobs))

  @doc """
  Exports the document.

  Modes: `:snapshot`, `:updates` (everything), `{:updates, version_vector}` (changes since the
  given version), `{:shallow_snapshot, frontiers}`, `{:state_only, frontiers | nil}`,
  `{:snapshot_at, frontiers}` and `{:updates_in_range, [{peer, start, end}]}`.
  """
  @spec export(t(), export_mode()) :: {:ok, binary()} | {:error, Lorax.Error.t()}
  def export(%__MODULE__{ref: ref}, mode \\ :snapshot), do: Native.doc_export(ref, mode)

  @doc "Like `export/2`, raising on failure."
  @spec export!(t(), export_mode()) :: binary()
  def export!(doc, mode \\ :snapshot), do: bang(export(doc, mode))

  @doc """
  Commits pending operations as a change.

  Options: `message:` (persisted), `origin:` (not persisted), `timestamp:` (seconds since the
  Unix epoch).
  """
  @spec commit(t(), keyword()) :: :ok
  def commit(%__MODULE__{ref: ref}, opts \\ []) do
    Native.doc_commit(
      ref,
      Keyword.get(opts, :message),
      Keyword.get(opts, :origin),
      Keyword.get(opts, :timestamp)
    )
  end

  @doc "Returns the document's peer id."
  @spec peer_id(t()) :: peer_id()
  def peer_id(%__MODULE__{ref: ref}), do: Native.doc_peer_id(ref)

  @doc "Sets the peer id. Fails if the document already has operations from another peer id."
  @spec set_peer_id(t(), peer_id()) :: :ok | {:error, Lorax.Error.t()}
  def set_peer_id(%__MODULE__{ref: ref}, peer_id) when is_integer(peer_id) and peer_id >= 0 do
    with {:ok, :ok} <- Native.doc_set_peer_id(ref, peer_id), do: :ok
  end

  @doc "Version vector of the operation log, as `%{peer_id => counter}`."
  @spec oplog_vv(t()) :: version_vector()
  def oplog_vv(%__MODULE__{ref: ref}), do: Native.doc_oplog_vv(ref)

  @doc "Version vector of the current state, as `%{peer_id => counter}`."
  @spec state_vv(t()) :: version_vector()
  def state_vv(%__MODULE__{ref: ref}), do: Native.doc_state_vv(ref)

  @doc "Frontiers of the operation log, as `[{peer_id, counter}]`."
  @spec oplog_frontiers(t()) :: frontiers()
  def oplog_frontiers(%__MODULE__{ref: ref}), do: Native.doc_oplog_frontiers(ref)

  @doc "Frontiers of the current state, as `[{peer_id, counter}]`."
  @spec state_frontiers(t()) :: frontiers()
  def state_frontiers(%__MODULE__{ref: ref}), do: Native.doc_state_frontiers(ref)

  @doc "Returns the root map container with the given name."
  @spec get_map(t(), String.t()) :: {:ok, Lorax.Map.t()} | {:error, Lorax.Error.t()}
  def get_map(%__MODULE__{ref: ref}, name) when is_binary(name), do: Native.doc_get_map(ref, name)

  @doc "Returns the root list container with the given name."
  @spec get_list(t(), String.t()) :: {:ok, Lorax.List.t()} | {:error, Lorax.Error.t()}
  def get_list(%__MODULE__{ref: ref}, name) when is_binary(name),
    do: Native.doc_get_list(ref, name)

  @doc "Returns the root movable list container with the given name."
  @spec get_movable_list(t(), String.t()) ::
          {:ok, Lorax.MovableList.t()} | {:error, Lorax.Error.t()}
  def get_movable_list(%__MODULE__{ref: ref}, name) when is_binary(name),
    do: Native.doc_get_movable_list(ref, name)

  @doc "Returns the root text container with the given name."
  @spec get_text(t(), String.t()) :: {:ok, Lorax.Text.t()} | {:error, Lorax.Error.t()}
  def get_text(%__MODULE__{ref: ref}, name) when is_binary(name),
    do: Native.doc_get_text(ref, name)

  @doc "Returns the root tree container with the given name."
  @spec get_tree(t(), String.t()) :: {:ok, Lorax.Tree.t()} | {:error, Lorax.Error.t()}
  def get_tree(%__MODULE__{ref: ref}, name) when is_binary(name),
    do: Native.doc_get_tree(ref, name)

  @doc "Returns the root counter container with the given name."
  @spec get_counter(t(), String.t()) :: {:ok, Lorax.Counter.t()} | {:error, Lorax.Error.t()}
  def get_counter(%__MODULE__{ref: ref}, name) when is_binary(name),
    do: Native.doc_get_counter(ref, name)

  for kind <- [:map, :list, :movable_list, :text, :tree, :counter] do
    native = :"doc_get_#{kind}"
    getter = :"get_#{kind}!"

    @doc "Like `get_#{kind}/2`, raising on failure."
    def unquote(getter)(%__MODULE__{ref: ref}, name) when is_binary(name) do
      bang(apply(Native, unquote(native), [ref, name]))
    end
  end

  @doc "Returns the document's shallow value (containers appear as `{:container_id, id}`)."
  @spec get_value(t()) :: term()
  def get_value(%__MODULE__{ref: ref}), do: Native.doc_get_value(ref)

  @doc "Returns the whole document as plain Elixir data, with containers resolved."
  @spec get_deep_value(t()) :: term()
  def get_deep_value(%__MODULE__{ref: ref}), do: Native.doc_get_deep_value(ref)

  defp bang({:ok, value}), do: value
  defp bang({:error, %Lorax.Error{} = error}), do: raise(error)
end
