defmodule Lorax.Doc do
  @moduledoc """
  A Loro document: the root of a tree of CRDT containers.

  A `Lorax.Doc` is a handle to a native document; it can be shared between processes of one
  node. Edits made through container handles are staged until `commit/2`. For an introduction
  see [Your first collaborative document](first_collaborative_document.md); for the model
  behind the terms used here, [CRDTs and the Loro model in Lorax](crdts_and_the_loro_model.md).

  Functions that can fail return `{:ok, result}` or `{:error, %Lorax.Error{}}`; each has a
  `!` variant that returns the result directly or raises `Lorax.Error`.

  ## Export modes

  `export/2` takes an `t:export_mode/0`:

  | Mode                                | Exports                                                              |
  | ----------------------------------- | -------------------------------------------------------------------- |
  | `:snapshot`                         | Full state and history. The default.                                 |
  | `:updates`                          | Every operation, without a state.                                    |
  | `{:updates, version_vector}`        | Operations the holder of `version_vector` lacks.                     |
  | `{:updates_in_range, [span]}`       | Operations in explicit `{peer, start, end}` spans.                   |
  | `{:shallow_snapshot, frontiers}`    | Current state and history since `frontiers`.                         |
  | `{:state_only, frontiers \\| nil}`   | State at `frontiers` (`nil` for latest) without history.             |
  | `{:snapshot_at, frontiers}`         | Snapshot of the document as it was at `frontiers`.                   |

  Any binary produced by `export/2` is accepted by `import/3`; a snapshot is also accepted by
  `from_snapshot/1`.

  ## Binaries

  Binaries passed to `import/3` and friends are read in place. Exports of 64 bytes or more are
  resource binaries backed by native memory. `import_batch/2` copies each blob once. See
  [Zero copy across the NIF boundary](zero_copy_across_the_nif_boundary.md).

  ## Versions

  Version vectors are maps `%{peer_id => counter}` with exclusive counters. Frontiers are lists
  of `{peer_id, counter}` operation ids with inclusive counters. See `t:version_vector/0` and
  `t:frontiers/0`.

  ## Examples

      iex> doc = Lorax.Doc.new(peer_id: 1)
      iex> {:ok, map} = Lorax.Doc.get_map(doc, "root")
      iex> :ok = Lorax.Map.put(map, "greeting", "hello")
      iex> :ok = Lorax.Doc.commit(doc)
      iex> Lorax.Doc.get_deep_value(doc)
      %{"root" => %{"greeting" => "hello"}}
  """

  alias Lorax.Config
  alias Lorax.Native

  defstruct [:ref]

  @typedoc "A handle to a native document."
  @type t :: %__MODULE__{ref: reference()}
  @typedoc "A peer id: an unsigned 64-bit integer."
  @type peer_id :: non_neg_integer()
  @typedoc "A version vector `%{peer_id => counter}`; counters are exclusive upper bounds."
  @type version_vector :: %{peer_id() => non_neg_integer()}
  @typedoc "Frontiers: the `{peer_id, counter}` ids of the latest operations of a version; counters are inclusive."
  @type frontiers :: [{peer_id(), integer()}]
  @typedoc "A span of operations of one peer: `{peer_id, start_counter, end_counter}`, end exclusive."
  @type span :: {peer_id(), integer(), integer()}
  @typedoc "What `export/2` produces; see the table in the module documentation."
  @type export_mode ::
          :snapshot
          | :updates
          | {:updates, version_vector()}
          | {:shallow_snapshot, frontiers()}
          | {:state_only, frontiers() | nil}
          | {:snapshot_at, frontiers()}
          | {:updates_in_range, [span()]}
  @typedoc """
  The outcome of an import: the spans applied (`:success`) and the spans waiting for missing
  dependencies (`:pending`, `nil` when none).
  """
  @type import_status :: %{success: [span()], pending: [span()] | nil}
  @typedoc "A container handle that supports cursors and nested values."
  @type container :: Lorax.Map.t() | Lorax.List.t() | Lorax.MovableList.t() | Lorax.Text.t()
  @typedoc "Any container handle."
  @type container_any :: container() | Lorax.Tree.t() | Lorax.Counter.t()
  @typedoc "One step of a path: a map key, a list index or a tree node id."
  @type path_element :: String.t() | non_neg_integer() | {peer_id(), integer()}
  @typedoc """
  The difference between two versions: one entry per changed container, in the order Loro
  produced them. The `diff` payload has the same shapes as in `Lorax.Event` (see
  `t:Lorax.Event.diff/0`); text `:attributes` appear only when non-empty, the tree root parent
  is `nil`, and containers inside values are `Lorax.*` structs, which keep the diff applicable
  to any document.
  """
  @type diff :: [%{container: String.t(), diff: Lorax.Event.diff()}]
  @typedoc """
  Metadata of a change, as returned by `get_change/2`: the id of its first operation, its
  Lamport timestamp, wall-clock timestamp, commit message, dependencies and operation count.
  """
  @type change :: %{
          id: {peer_id(), integer()},
          lamport: non_neg_integer(),
          timestamp: integer(),
          message: String.t() | nil,
          deps: frontiers(),
          len: non_neg_integer()
        }

  defimpl Inspect do
    def inspect(%{ref: ref}, _opts), do: "#Lorax.Doc<peer: #{Lorax.Native.doc_peer_id(ref)}>"
  end

  @doc """
  Creates an empty document.

  Options:

    * `:peer_id` - the peer id (a u64); by default Loro generates a random one.
    * `:memory_budget` - limits for the document's memory, merged over the budget configured
      with `Lorax.Config`, or `nil` to create an unbounded document regardless of the
      configuration. See `set_memory_budget/2` for the keys.
    * `:record_timestamp` - whether commits record the wall-clock time; see
      `set_record_timestamp/2`.
    * `:change_merge_interval` - seconds within which local commits merge; see
      `set_change_merge_interval/2`.

  `:record_timestamp` and `:change_merge_interval` default to the `:doc` configuration of
  `Lorax.Config`, and to Loro's defaults when that has none.

  Raises `Lorax.Error` if the budget cannot be applied, for example because the spill
  directory cannot be created, and `ArgumentError` for invalid options.

      iex> Lorax.Doc.new(peer_id: 42) |> Lorax.Doc.peer_id()
      42
  """
  @spec new(keyword()) :: t()
  def new(opts \\ []) do
    opts =
      Keyword.validate!(opts, [
        :peer_id,
        :memory_budget,
        :record_timestamp,
        :change_merge_interval
      ])

    case Native.doc_new(Keyword.get(opts, :peer_id)) do
      {:ok, ref} ->
        %__MODULE__{ref: ref}
        |> apply_settings(opts)
        |> arm_budget!(Config.resolve_budget(opts))

      {:error, error} ->
        raise error
    end
  end

  @doc """
  Restores a document from a snapshot produced by `export(doc, :snapshot)`.

  The restored document has a new random peer id. The `:memory_budget` option works as in
  `new/1`, as do `:record_timestamp` and `:change_merge_interval`; the budget is armed before the snapshot is imported, so the import limits and the
  spilling apply to the restore itself.

      iex> doc = Lorax.Doc.new()
      iex> {:ok, map} = Lorax.Doc.get_map(doc, "m")
      iex> :ok = Lorax.Map.put(map, "a", 1)
      iex> {:ok, copy} = doc |> Lorax.Doc.export!() |> Lorax.Doc.from_snapshot()
      iex> Lorax.Doc.get_deep_value(copy)
      %{"m" => %{"a" => 1}}
  """
  @spec from_snapshot(binary(), keyword()) :: {:ok, t()} | {:error, Lorax.Error.t()}
  def from_snapshot(bytes, opts \\ []) when is_binary(bytes) do
    opts = Keyword.validate!(opts, [:memory_budget, :record_timestamp, :change_merge_interval])

    budget =
      case Config.resolve_budget(opts) do
        [] -> nil
        budget -> budget
      end

    with {:ok, ref} <- Native.doc_from_snapshot(bytes, budget) do
      {:ok, apply_settings(%__MODULE__{ref: ref}, opts)}
    end
  end

  @doc "Like `from_snapshot/2`, raising on failure."
  @spec from_snapshot!(binary(), keyword()) :: t()
  def from_snapshot!(bytes, opts \\ []), do: bang(from_snapshot(bytes, opts))

  @doc """
  Imports updates or a snapshot into the document.

  Options: `origin:` a string reported to subscribers as the origin of the change.

  Returns the import status, see `t:import_status/0`. Importing the same bytes twice is
  harmless. Pending local operations are committed first.

      iex> a = Lorax.Doc.new(peer_id: 1)
      iex> b = Lorax.Doc.new(peer_id: 2)
      iex> {:ok, map} = Lorax.Doc.get_map(a, "m")
      iex> :ok = Lorax.Map.put(map, "k", "v")
      iex> {:ok, %{pending: nil}} = Lorax.Doc.import(b, Lorax.Doc.export!(a))
      iex> Lorax.Doc.get_deep_value(b)
      %{"m" => %{"k" => "v"}}
  """
  @spec import(t(), binary(), keyword()) :: {:ok, import_status()} | {:error, Lorax.Error.t()}
  def import(%__MODULE__{ref: ref} = doc, bytes, opts \\ []) when is_binary(bytes) do
    ref |> Native.doc_import(bytes, Keyword.get(opts, :origin)) |> checked(doc)
  end

  @doc "Like `import/3`, raising on failure."
  @spec import!(t(), binary(), keyword()) :: import_status()
  def import!(doc, bytes, opts \\ []), do: bang(import(doc, bytes, opts))

  @doc "Imports several blobs at once, resolving dependencies between them."
  @spec import_batch(t(), [binary()]) :: {:ok, import_status()} | {:error, Lorax.Error.t()}
  def import_batch(%__MODULE__{ref: ref} = doc, blobs) when is_list(blobs) do
    ref |> Native.doc_import_batch(blobs) |> checked(doc)
  end

  @doc "Like `import_batch/2`, raising on failure."
  @spec import_batch!(t(), [binary()]) :: import_status()
  def import_batch!(doc, blobs), do: bang(import_batch(doc, blobs))

  @doc """
  Exports the document.

  The `mode` (default `:snapshot`) is an `t:export_mode/0`, tabulated in the module
  documentation. Pending operations are committed first.

      iex> doc = Lorax.Doc.new()
      iex> {:ok, bytes} = Lorax.Doc.export(doc, {:updates, %{}})
      iex> is_binary(bytes)
      true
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
  def commit(%__MODULE__{ref: ref} = doc, opts \\ []) do
    ref
    |> Native.doc_commit(
      Keyword.get(opts, :message),
      Keyword.get(opts, :origin),
      Keyword.get(opts, :timestamp)
    )
    |> checked(doc)
  end

  @doc """
  Returns the document's peer id.

      iex> Lorax.Doc.new(peer_id: 5) |> Lorax.Doc.peer_id()
      5
  """
  @spec peer_id(t()) :: peer_id()
  def peer_id(%__MODULE__{ref: ref}), do: Native.doc_peer_id(ref)

  @doc "Sets the peer id. Fails if the document already has operations from another peer id."
  @spec set_peer_id(t(), peer_id()) :: :ok | {:error, Lorax.Error.t()}
  def set_peer_id(%__MODULE__{ref: ref}, peer_id) when is_integer(peer_id) and peer_id >= 0 do
    with {:ok, :ok} <- Native.doc_set_peer_id(ref, peer_id), do: :ok
  end

  @doc """
  Version vector of the operation log, as `%{peer_id => counter}`.

      iex> doc = Lorax.Doc.new(peer_id: 1)
      iex> {:ok, text} = Lorax.Doc.get_text(doc, "t")
      iex> :ok = Lorax.Text.insert(text, 0, "abc")
      iex> :ok = Lorax.Doc.commit(doc)
      iex> Lorax.Doc.oplog_vv(doc)
      %{1 => 3}
  """
  @spec oplog_vv(t()) :: version_vector()
  def oplog_vv(%__MODULE__{ref: ref}), do: Native.doc_oplog_vv(ref)

  @doc "Version vector of the current state, as `%{peer_id => counter}`."
  @spec state_vv(t()) :: version_vector()
  def state_vv(%__MODULE__{ref: ref}), do: Native.doc_state_vv(ref)

  @doc """
  Frontiers of the operation log, as `[{peer_id, counter}]`.

      iex> doc = Lorax.Doc.new(peer_id: 1)
      iex> {:ok, text} = Lorax.Doc.get_text(doc, "t")
      iex> :ok = Lorax.Text.insert(text, 0, "abc")
      iex> :ok = Lorax.Doc.commit(doc)
      iex> Lorax.Doc.oplog_frontiers(doc)
      [{1, 2}]
  """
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

  @doc """
  Returns the whole document as plain Elixir data, with containers resolved.

      iex> doc = Lorax.Doc.new()
      iex> {:ok, list} = Lorax.Doc.get_list(doc, "l")
      iex> :ok = Lorax.List.push(list, 1)
      iex> Lorax.Doc.get_deep_value(doc)
      %{"l" => [1]}
  """
  @spec get_deep_value(t()) :: term()
  def get_deep_value(%__MODULE__{ref: ref}), do: Native.doc_get_deep_value(ref)

  # -- Time travel, forking and diffs ----------------------------------------------------------

  @doc """
  Checks the document out to the version named by `frontiers`, detaching it: the state shows
  that version and edits are refused until `checkout_to_latest/1` or `attach/1`.
  """
  @spec checkout(t(), frontiers()) :: :ok | {:error, Lorax.Error.t()}
  def checkout(%__MODULE__{ref: ref}, frontiers) when is_list(frontiers),
    do: unit(Native.doc_checkout(ref, frontiers))

  @doc "Like `checkout/2`, raising on failure."
  @spec checkout!(t(), frontiers()) :: :ok
  def checkout!(doc, frontiers), do: bang(checkout(doc, frontiers))

  @doc "Checks the document out to the latest version and re-attaches it."
  @spec checkout_to_latest(t()) :: :ok | {:error, Lorax.Error.t()}
  def checkout_to_latest(%__MODULE__{ref: ref}), do: unit(Native.doc_checkout_to_latest(ref))

  @doc "Like `checkout_to_latest/1`, raising on failure."
  @spec checkout_to_latest!(t()) :: :ok
  def checkout_to_latest!(doc), do: bang(checkout_to_latest(doc))

  @doc "Makes the document follow the latest version again (same as `checkout_to_latest/1`)."
  @spec attach(t()) :: :ok | {:error, Lorax.Error.t()}
  def attach(%__MODULE__{ref: ref}), do: unit(Native.doc_attach(ref))

  @doc "Like `attach/1`, raising on failure."
  @spec attach!(t()) :: :ok
  def attach!(doc), do: bang(attach(doc))

  @doc "Detaches the document from the latest version without changing the visible state."
  @spec detach(t()) :: :ok
  def detach(%__MODULE__{ref: ref}), do: Native.doc_detach(ref)

  @doc """
  Returns true when the document is detached (checked out to an old version).

      iex> Lorax.Doc.new() |> Lorax.Doc.detached?()
      false
  """
  @spec detached?(t()) :: boolean()
  def detached?(%__MODULE__{ref: ref}), do: Native.doc_is_detached(ref)

  @doc """
  Creates an independent copy of the document, with a fresh peer id.

  The copy inherits the memory budget of `doc`. If `doc` has none, the budget configured with
  `Lorax.Config` applies. The `:memory_budget` option replaces both, merged over the configured
  budget as in `new/1`; spill files of the copy are separate from those of `doc`.

      iex> doc = Lorax.Doc.new(peer_id: 1)
      iex> Lorax.Doc.peer_id(Lorax.Doc.fork(doc)) != 1
      true
  """
  @spec fork(t(), keyword()) :: t()
  def fork(%__MODULE__{ref: ref} = doc, opts \\ []) do
    opts = Keyword.validate!(opts, [:memory_budget])
    %__MODULE__{ref: Native.doc_fork(ref)} |> arm_fork_budget!(doc, opts)
  end

  @doc "Creates an independent copy of the document as it was at `frontiers`, with the budget rules of `fork/2`."
  @spec fork_at(t(), frontiers(), keyword()) :: {:ok, t()} | {:error, Lorax.Error.t()}
  def fork_at(%__MODULE__{ref: ref} = doc, frontiers, opts \\ []) when is_list(frontiers) do
    opts = Keyword.validate!(opts, [:memory_budget])

    with {:ok, forked} <- Native.doc_fork_at(ref, frontiers) do
      {:ok, %__MODULE__{ref: forked} |> arm_fork_budget!(doc, opts)}
    end
  end

  @doc "Like `fork_at/3`, raising on failure."
  @spec fork_at!(t(), frontiers(), keyword()) :: t()
  def fork_at!(doc, frontiers, opts \\ []), do: bang(fork_at(doc, frontiers, opts))

  @doc """
  Computes what changed between the versions `from` and `to` (both frontiers).

  See the `t:diff/0` type for the shape. Apply it to another document with `apply_diff/2`.
  """
  @spec diff(t(), frontiers(), frontiers()) :: {:ok, diff()} | {:error, Lorax.Error.t()}
  def diff(%__MODULE__{ref: ref}, from, to) when is_list(from) and is_list(to),
    do: Native.doc_diff(ref, from, to)

  @doc "Like `diff/3`, raising on failure."
  @spec diff!(t(), frontiers(), frontiers()) :: diff()
  def diff!(doc, from, to), do: bang(diff(doc, from, to))

  @doc "Applies a diff produced by `diff/3` as new local operations."
  @spec apply_diff(t(), diff()) :: :ok | {:error, Lorax.Error.t()}
  def apply_diff(%__MODULE__{ref: ref}, diff) when is_list(diff),
    do: unit(Native.doc_apply_diff(ref, diff))

  @doc "Like `apply_diff/2`, raising on failure."
  @spec apply_diff!(t(), diff()) :: :ok
  def apply_diff!(doc, diff), do: bang(apply_diff(doc, diff))

  @doc """
  Reverts the document to `frontiers` by generating new operations that undo everything
  since; history is preserved.
  """
  @spec revert_to(t(), frontiers()) :: :ok | {:error, Lorax.Error.t()}
  def revert_to(%__MODULE__{ref: ref}, frontiers) when is_list(frontiers),
    do: unit(Native.doc_revert_to(ref, frontiers))

  @doc "Like `revert_to/2`, raising on failure."
  @spec revert_to!(t(), frontiers()) :: :ok
  def revert_to!(doc, frontiers), do: bang(revert_to(doc, frontiers))

  # -- Lookup -----------------------------------------------------------------------------------

  @doc """
  Looks a container up by its id string (as in `%Lorax.Map{id: id}`).

  Returns `{:ok, nil}` when no such container exists.
  """
  @spec get_container(t(), String.t()) :: {:ok, container_any() | nil} | {:error, Lorax.Error.t()}
  def get_container(%__MODULE__{ref: ref}, id) when is_binary(id),
    do: Native.doc_get_container(ref, id)

  @doc "Like `get_container/2`, raising on failure."
  @spec get_container!(t(), String.t()) :: container_any() | nil
  def get_container!(doc, id), do: bang(get_container(doc, id))

  @doc """
  Reads the value at a path from the document root, e.g. `["users", 0, "name"]`.

  Elements are map keys (strings), list indexes (integers) or tree node ids (`{peer, counter}`).
  Returns `{:ok, nil}` when nothing is there.
  """
  @spec get_by_path(t(), [path_element()]) :: {:ok, term()} | {:error, Lorax.Error.t()}
  def get_by_path(%__MODULE__{ref: ref}, path) when is_list(path),
    do: Native.doc_get_by_path(ref, path)

  @doc "Like `get_by_path/2`, raising on failure."
  @spec get_by_path!(t(), [path_element()]) :: term()
  def get_by_path!(doc, path), do: bang(get_by_path(doc, path))

  @doc """
  Reads the value at a slash-separated path such as `"users/0/name"`; `nil` if absent.

      iex> doc = Lorax.Doc.new()
      iex> {:ok, map} = Lorax.Doc.get_map(doc, "users")
      iex> :ok = Lorax.Map.put(map, "name", "ann")
      iex> Lorax.Doc.get_by_str_path(doc, "users/name")
      "ann"
  """
  @spec get_by_str_path(t(), String.t()) :: term()
  def get_by_str_path(%__MODULE__{ref: ref}, path) when is_binary(path),
    do: Native.doc_get_by_str_path(ref, path)

  @doc """
  Evaluates a JSONPath query (for example `"$.users[*].name"`) and returns the matches, which
  are plain values or container structs.
  """
  @spec jsonpath(t(), String.t()) :: {:ok, [term()]} | {:error, Lorax.Error.t()}
  def jsonpath(%__MODULE__{ref: ref}, path) when is_binary(path),
    do: Native.doc_jsonpath(ref, path)

  @doc "Like `jsonpath/2`, raising on failure."
  @spec jsonpath!(t(), String.t()) :: [term()]
  def jsonpath!(doc, path), do: bang(jsonpath(doc, path))

  @doc """
  Returns metadata of the change containing operation `{peer, counter}`, or `nil`.

  The map has `:id` (first operation of the change), `:lamport`, `:timestamp`, `:message`,
  `:deps` (frontiers) and `:len` (operation count).
  """
  @spec get_change(t(), {peer_id(), integer()}) ::
          {:ok, change() | nil} | {:error, Lorax.Error.t()}
  def get_change(%__MODULE__{ref: ref}, {_peer, _counter} = id),
    do: Native.doc_get_change(ref, id)

  @doc "Like `get_change/2`, raising on failure."
  @spec get_change!(t(), {peer_id(), integer()}) :: change() | nil
  def get_change!(doc, id), do: bang(get_change(doc, id))

  # -- Statistics and configuration -------------------------------------------------------------

  @doc """
  Number of operations in the document's history.

      iex> Lorax.Doc.new() |> Lorax.Doc.len_ops()
      0
  """
  @spec len_ops(t()) :: non_neg_integer()
  def len_ops(%__MODULE__{ref: ref}), do: Native.doc_len_ops(ref)

  @doc "Number of changes (commits) in the document's history."
  @spec len_changes(t()) :: non_neg_integer()
  def len_changes(%__MODULE__{ref: ref}), do: Native.doc_len_changes(ref)

  @doc "Returns true when the document was created from a shallow snapshot (history trimmed)."
  @spec shallow?(t()) :: boolean()
  def shallow?(%__MODULE__{ref: ref}), do: Native.doc_is_shallow(ref)

  @doc "Version vector at which the shallow history starts (empty when not shallow)."
  @spec shallow_since_vv(t()) :: version_vector()
  def shallow_since_vv(%__MODULE__{ref: ref}), do: Native.doc_shallow_since_vv(ref)

  @doc "Frontiers at which the shallow history starts (empty when not shallow)."
  @spec shallow_since_frontiers(t()) :: frontiers()
  def shallow_since_frontiers(%__MODULE__{ref: ref}), do: Native.doc_shallow_since_frontiers(ref)

  @doc "Chooses whether commits record the current time (off by default)."
  @spec set_record_timestamp(t(), boolean()) :: :ok
  def set_record_timestamp(%__MODULE__{ref: ref}, record) when is_boolean(record),
    do: Native.doc_set_record_timestamp(ref, record)

  @doc """
  Sets the interval in seconds within which consecutive local commits by the same peer are
  merged into one change.
  """
  @spec set_change_merge_interval(t(), integer()) :: :ok
  def set_change_merge_interval(%__MODULE__{ref: ref}, interval) when is_integer(interval),
    do: Native.doc_set_change_merge_interval(ref, interval)

  @doc "Sets the message of the next commit."
  @spec set_next_commit_message(t(), String.t()) :: :ok
  def set_next_commit_message(%__MODULE__{ref: ref}, message) when is_binary(message),
    do: Native.doc_set_next_commit_message(ref, message)

  @doc "Sets the origin of the next commit."
  @spec set_next_commit_origin(t(), String.t()) :: :ok
  def set_next_commit_origin(%__MODULE__{ref: ref}, origin) when is_binary(origin),
    do: Native.doc_set_next_commit_origin(ref, origin)

  @doc "Compacts the in-memory change store, trading a little CPU for memory."
  @spec compact_change_store(t()) :: :ok
  def compact_change_store(%__MODULE__{ref: ref}), do: Native.doc_compact_change_store(ref)

  # -- Memory -----------------------------------------------------------------------------------

  @typedoc """
  The memory limits of a document, as a keyword list of the limits that are set; see
  `t:Lorax.Config.memory_budget/0`. An empty list means unbounded.
  """
  @type memory_budget :: Lorax.Config.memory_budget()

  @typedoc """
  Estimated memory use of a document, in bytes. `:total_bytes` is the sum of the RAM fields;
  `:spilled_disk_bytes` is what lives in spill files and is not part of it.
  """
  @type memory_stats :: %{
          total_bytes: non_neg_integer(),
          state_bytes: non_neg_integer(),
          value_cache_bytes: non_neg_integer(),
          kv_bytes: non_neg_integer(),
          block_cache_bytes: non_neg_integer(),
          change_cache_bytes: non_neg_integer(),
          dag_bytes: non_neg_integer(),
          arena_bytes: non_neg_integer(),
          pending_bytes: non_neg_integer(),
          history_cache_bytes: non_neg_integer(),
          diff_calc_bytes: non_neg_integer(),
          undo_bytes: non_neg_integer(),
          uncommitted_txn_bytes: non_neg_integer(),
          spilled_disk_bytes: non_neg_integer()
        }

  @doc """
  Replaces the document's memory budget.

  `budget` is a keyword list with any of `:max_doc_bytes`, `:high_watermark_bytes`,
  `:target_watermark_bytes`, `:max_import_blob_bytes`, `:max_pending_bytes`,
  `:max_kv_block_cache_bytes`, `:max_decoded_value_cache_bytes`, `:max_undo_bytes` (all
  non-negative byte counts) and `:spill_dir` (a path). Keys that are absent are unlimited, so
  `[]` removes every limit. The budget is not merged with the configured one; see
  `Lorax.Config` for the meaning of each key and
  [How to bound memory and spill to disk](bound_memory_and_spill_to_disk.md) for how to
  choose them.

  Moving the document to a new `:spill_dir` creates the files and writes the document's tables
  to them, which blocks on disk; the call runs on a dirty IO scheduler. If the directory
  cannot be created or written, `{:error, %Lorax.Error{}}` is returned and the document is
  unchanged.

      iex> doc = Lorax.Doc.new()
      iex> Lorax.Doc.set_memory_budget(doc, max_doc_bytes: 64_000_000)
      :ok
      iex> Lorax.Doc.memory_budget(doc)
      [max_doc_bytes: 64000000]
  """
  @spec set_memory_budget(t(), keyword()) :: :ok | {:error, Lorax.Error.t()}
  def set_memory_budget(%__MODULE__{ref: ref} = doc, budget) when is_list(budget) do
    budget = Config.validate_budget!(budget)

    with {:ok, :ok} <- Native.doc_set_memory_budget(ref, budget) do
      Lorax.Spill.check(doc)
    end
  end

  @doc "Like `set_memory_budget/2`, raising on failure."
  @spec set_memory_budget!(t(), keyword()) :: :ok
  def set_memory_budget!(doc, budget), do: bang(set_memory_budget(doc, budget))

  @doc """
  Returns the document's memory budget as a keyword list of the limits that are set, and
  `[]` for an unbounded document.
  """
  @spec memory_budget(t()) :: memory_budget()
  def memory_budget(%__MODULE__{ref: ref}), do: Native.doc_memory_budget(ref)

  @doc """
  Returns the estimated memory use of the document; see `t:memory_stats/0`.

  The numbers are estimates maintained by Loro, not allocator measurements. They are cheap
  enough to poll from a telemetry reporter.
  """
  @spec memory_stats(t()) :: memory_stats()
  def memory_stats(%__MODULE__{ref: ref}), do: Native.doc_memory_stats(ref)

  @doc """
  Returns and clears the first failure to write spill files since the last call.

  Returns `{:ok, nil}` when there was none, and always for a document without `:spill_dir`.
  A failed write leaves the data in memory, so nothing is lost, but the document keeps growing
  instead of moving to disk. Lorax checks after writes by default and reports through
  `Lorax.Telemetry`; call this yourself when `Lorax.Config` has `check_errors: false`.
  """
  @spec take_spill_error(t()) :: {:ok, String.t() | nil}
  def take_spill_error(%__MODULE__{ref: ref}), do: {:ok, Native.doc_take_spill_error(ref)}

  @doc """
  Frees caches and moves cold container states out of memory as far as possible, and returns
  the estimated number of bytes released.

  With a `:spill_dir` the states are written to disk, so the call runs on a dirty IO
  scheduler.
  """
  @spec reclaim_memory(t()) :: non_neg_integer()
  def reclaim_memory(%__MODULE__{ref: ref}), do: Native.doc_reclaim_memory(ref)

  @doc """
  Like `reclaim_memory/1`, but fails with kind `:memory_limit_exceeded` if the document is
  still above `:max_doc_bytes` afterwards. On success returns the resulting `t:memory_stats/0`.
  """
  @spec reclaim_to_budget(t()) :: {:ok, memory_stats()} | {:error, Lorax.Error.t()}
  def reclaim_to_budget(%__MODULE__{ref: ref}), do: Native.doc_reclaim_to_budget(ref)

  @doc "Like `reclaim_to_budget/1`, raising on failure."
  @spec reclaim_to_budget!(t()) :: memory_stats()
  def reclaim_to_budget!(doc), do: bang(reclaim_to_budget(doc))

  @doc "Drops the cached history indices that speed up checkouts; they are rebuilt on demand."
  @spec free_history_cache(t()) :: :ok
  def free_history_cache(%__MODULE__{ref: ref}), do: Native.doc_free_history_cache(ref)

  @doc "Drops the cached diff calculator that speeds up checkouts; it is rebuilt on demand."
  @spec free_diff_calculator(t()) :: :ok
  def free_diff_calculator(%__MODULE__{ref: ref}), do: Native.doc_free_diff_calculator(ref)

  # -- JSON updates -----------------------------------------------------------------------------

  @doc """
  Exports the changes between two version vectors as a JSON string (the human readable
  counterpart of `export(doc, {:updates, vv})`).
  """
  @spec export_json_updates(t(), version_vector(), version_vector()) ::
          {:ok, String.t()} | {:error, Lorax.Error.t()}
  def export_json_updates(%__MODULE__{ref: ref}, start_vv, end_vv)
      when is_map(start_vv) and is_map(end_vv),
      do: Native.doc_export_json_updates(ref, start_vv, end_vv)

  @doc "Like `export_json_updates/3`, raising on failure."
  @spec export_json_updates!(t(), version_vector(), version_vector()) :: String.t()
  def export_json_updates!(doc, start_vv, end_vv),
    do: bang(export_json_updates(doc, start_vv, end_vv))

  @doc "Imports a JSON string produced by `export_json_updates/3`."
  @spec import_json_updates(t(), String.t()) :: {:ok, import_status()} | {:error, Lorax.Error.t()}
  def import_json_updates(%__MODULE__{ref: ref} = doc, json) when is_binary(json),
    do: ref |> Native.doc_import_json_updates(json) |> checked(doc)

  @doc "Like `import_json_updates/2`, raising on failure."
  @spec import_json_updates!(t(), String.t()) :: import_status()
  def import_json_updates!(doc, json), do: bang(import_json_updates(doc, json))

  # -- Version conversion -----------------------------------------------------------------------

  @doc "Converts frontiers to a version vector; `nil` if the frontiers are unknown to the document."
  @spec frontiers_to_vv(t(), frontiers()) ::
          {:ok, version_vector() | nil} | {:error, Lorax.Error.t()}
  def frontiers_to_vv(%__MODULE__{ref: ref}, frontiers) when is_list(frontiers),
    do: Native.doc_frontiers_to_vv(ref, frontiers)

  @doc "Like `frontiers_to_vv/2`, raising on failure."
  @spec frontiers_to_vv!(t(), frontiers()) :: version_vector() | nil
  def frontiers_to_vv!(doc, frontiers), do: bang(frontiers_to_vv(doc, frontiers))

  @doc "Converts a version vector to frontiers."
  @spec vv_to_frontiers(t(), version_vector()) :: {:ok, frontiers()} | {:error, Lorax.Error.t()}
  def vv_to_frontiers(%__MODULE__{ref: ref}, vv) when is_map(vv),
    do: Native.doc_vv_to_frontiers(ref, vv)

  @doc "Like `vv_to_frontiers/2`, raising on failure."
  @spec vv_to_frontiers!(t(), version_vector()) :: frontiers()
  def vv_to_frontiers!(doc, vv), do: bang(vv_to_frontiers(doc, vv))

  @doc "Compares the document's current version with `frontiers`: `:lt`, `:eq` or `:gt`."
  @spec cmp_with_frontiers(t(), frontiers()) :: {:ok, :lt | :eq | :gt} | {:error, Lorax.Error.t()}
  def cmp_with_frontiers(%__MODULE__{ref: ref}, frontiers) when is_list(frontiers),
    do: Native.doc_cmp_with_frontiers(ref, frontiers)

  @doc "Like `cmp_with_frontiers/2`, raising on failure."
  @spec cmp_with_frontiers!(t(), frontiers()) :: :lt | :eq | :gt
  def cmp_with_frontiers!(doc, frontiers), do: bang(cmp_with_frontiers(doc, frontiers))

  # -- Cursors ----------------------------------------------------------------------------------

  @doc """
  Resolves a cursor to its current position.

  Returns `%{pos: index, side: :left | :middle | :right, update: cursor | nil}`; `update` is a
  refreshed cursor to store when the anchor operation has been removed from history.
  """
  @spec cursor_pos(t(), Lorax.Cursor.t()) ::
          {:ok,
           %{pos: non_neg_integer(), side: Lorax.Cursor.side(), update: Lorax.Cursor.t() | nil}}
          | {:error, Lorax.Error.t()}
  def cursor_pos(%__MODULE__{ref: ref}, %Lorax.Cursor{bytes: bytes}) do
    with {:ok, {pos, side, update}} <- Native.doc_cursor_pos(ref, bytes) do
      update = update && %Lorax.Cursor{bytes: update}
      {:ok, %{pos: pos, side: side, update: update}}
    end
  end

  @doc "Like `cursor_pos/2`, raising on failure."
  @spec cursor_pos!(t(), Lorax.Cursor.t()) :: %{
          pos: non_neg_integer(),
          side: Lorax.Cursor.side(),
          update: Lorax.Cursor.t() | nil
        }
  def cursor_pos!(doc, cursor), do: bang(cursor_pos(doc, cursor))

  # -- Subscriptions -----------------------------------------------------------------------------

  @doc "Subscribes `pid` (default: the caller) to every change of the document, until it unsubscribes or `pid` exits. See `Lorax.Events`."
  @spec subscribe(t(), pid()) :: {:ok, Lorax.Subscription.t()} | {:error, Lorax.Error.t()}
  defdelegate subscribe(doc, pid \\ self()), to: Lorax.Events

  @doc "Subscribes `pid` to a single container of the document. See `Lorax.Events.subscribe/3`."
  @spec subscribe(t(), struct() | String.t(), pid()) ::
          {:ok, Lorax.Subscription.t()} | {:error, Lorax.Error.t()}
  defdelegate subscribe(doc, container, pid), to: Lorax.Events

  @doc "Subscribes `pid` to local update binaries. See `Lorax.Events.subscribe_local_update/2`."
  @spec subscribe_local_update(t(), pid()) ::
          {:ok, Lorax.Subscription.t()} | {:error, Lorax.Error.t()}
  defdelegate subscribe_local_update(doc, pid \\ self()), to: Lorax.Events

  @doc "Subscribes `pid` to a JSONPath query. See `Lorax.Events.subscribe_jsonpath/3`."
  @spec subscribe_jsonpath(t(), String.t(), pid()) ::
          {:ok, Lorax.Subscription.t()} | {:error, Lorax.Error.t()}
  defdelegate subscribe_jsonpath(doc, path, pid \\ self()), to: Lorax.Events

  @doc "Cancels a subscription (idempotent). See `Lorax.Events.unsubscribe/1`."
  @spec unsubscribe(Lorax.Subscription.t()) :: :ok
  defdelegate unsubscribe(subscription), to: Lorax.Events

  defp apply_settings(%__MODULE__{ref: ref} = doc, opts) do
    case Config.setting(opts, :doc, :record_timestamp) do
      nil -> :ok
      record -> Native.doc_set_record_timestamp(ref, record)
    end

    case Config.setting(opts, :doc, :change_merge_interval) do
      nil -> :ok
      interval -> Native.doc_set_change_merge_interval(ref, interval)
    end

    doc
  end

  defp arm_budget!(doc, []), do: doc

  defp arm_budget!(%__MODULE__{} = doc, budget) do
    set_memory_budget!(doc, budget)
    doc
  end

  # A fork inherits the budget of its source. Only when the source is unbounded does the
  # configured budget apply, and an explicit option always wins.
  defp arm_fork_budget!(forked, source, opts) do
    cond do
      Keyword.has_key?(opts, :memory_budget) -> arm_budget!(forked, Config.resolve_budget(opts))
      memory_budget(source) == [] -> arm_budget!(forked, Config.resolve_budget([]))
      true -> forked
    end
  end

  defp checked(result, doc) do
    Lorax.Spill.check(doc)
    result
  end

  defp unit({:ok, :ok}), do: :ok
  defp unit({:error, _} = error), do: error

  defp bang(:ok), do: :ok
  defp bang({:ok, value}), do: value
  defp bang({:error, %Lorax.Error{} = error}), do: raise(error)
end
