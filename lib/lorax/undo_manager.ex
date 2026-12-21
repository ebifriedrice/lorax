defmodule Lorax.UndoManager do
  @moduledoc """
  Undo and redo for the local peer's changes in a document.

  The manager records the changes made by the document's peer id at the time of creation;
  changes imported from other peers are never undone. Edits are grouped into undo steps at
  commit boundaries (see `set_merge_interval/2` and `group_start/1`), so call
  `Lorax.Doc.commit/2` after each logical edit. See [How to undo and redo](undo_and_redo.md).

      iex> doc = Lorax.Doc.new(peer_id: 1)
      iex> {:ok, map} = Lorax.Doc.get_map(doc, "m")
      iex> undo = Lorax.UndoManager.new(doc)
      iex> :ok = Lorax.Map.put(map, "k", 1)
      iex> :ok = Lorax.Doc.commit(doc)
      iex> Lorax.UndoManager.undo(undo)
      {:ok, true}
      iex> Lorax.Map.get(map, "k")
      nil
      iex> Lorax.UndoManager.redo(undo)
      {:ok, true}
  """

  alias Lorax.Native

  defstruct [:ref]

  @typedoc "A handle to a native undo manager."
  @type t :: %__MODULE__{ref: reference()}

  defimpl Inspect do
    def inspect(_undo, _opts), do: "#Lorax.UndoManager<>"
  end

  @doc """
  Creates an undo manager bound to `doc` (and to its current peer id).

  Options:

    * `:max_undo_steps` - depth of the undo stack; see `set_max_undo_steps/2`.
    * `:merge_interval` - milliseconds within which commits merge into one step; see
      `set_merge_interval/2`.

  Both default to the `:undo` configuration of `Lorax.Config`, and to Loro's defaults (100
  steps, no merging) when that has none.
  """
  @spec new(Lorax.Doc.t(), keyword()) :: t()
  def new(%Lorax.Doc{ref: ref}, opts \\ []) do
    opts = Keyword.validate!(opts, [:max_undo_steps, :merge_interval])
    undo = %__MODULE__{ref: Native.undo_new(ref)}

    case Lorax.Config.setting(opts, :undo, :max_undo_steps) do
      nil -> :ok
      steps -> set_max_undo_steps(undo, steps)
    end

    case Lorax.Config.setting(opts, :undo, :merge_interval) do
      nil -> :ok
      ms -> set_merge_interval(undo, ms)
    end

    undo
  end

  @doc """
  Undoes the most recent step. Returns `{:ok, true}` if operations were generated, and
  `{:ok, false}` if there was nothing (effective) to undo.
  """
  @spec undo(t()) :: {:ok, boolean()} | {:error, Lorax.Error.t()}
  def undo(%__MODULE__{ref: ref}), do: Native.undo_undo(ref)

  @doc "Like `undo/1` but raises on error and returns the boolean."
  @spec undo!(t()) :: boolean()
  def undo!(undo), do: bang(undo(undo))

  @doc "Redoes the most recently undone step. See `undo/1` for the result."
  @spec redo(t()) :: {:ok, boolean()} | {:error, Lorax.Error.t()}
  def redo(%__MODULE__{ref: ref}), do: Native.undo_redo(ref)

  @doc "Like `redo/1` but raises on error and returns the boolean."
  @spec redo!(t()) :: boolean()
  def redo!(undo), do: bang(redo(undo))

  @doc "Whether the undo stack has any step."
  @spec can_undo?(t()) :: boolean()
  def can_undo?(%__MODULE__{ref: ref}), do: Native.undo_can_undo(ref)

  @doc "Whether the redo stack has any step."
  @spec can_redo?(t()) :: boolean()
  def can_redo?(%__MODULE__{ref: ref}), do: Native.undo_can_redo(ref)

  @doc "Number of steps on the undo stack."
  @spec undo_count(t()) :: non_neg_integer()
  def undo_count(%__MODULE__{ref: ref}), do: Native.undo_undo_count(ref)

  @doc "Number of steps on the redo stack."
  @spec redo_count(t()) :: non_neg_integer()
  def redo_count(%__MODULE__{ref: ref}), do: Native.undo_redo_count(ref)

  @doc "Closes the current undo step so that the next edit starts a new one."
  @spec record_new_checkpoint(t()) :: :ok | {:error, Lorax.Error.t()}
  def record_new_checkpoint(%__MODULE__{ref: ref}),
    do: unit(Native.undo_record_new_checkpoint(ref))

  @doc "Sets the maximum number of undo steps (default 100)."
  @spec set_max_undo_steps(t(), non_neg_integer()) :: :ok
  def set_max_undo_steps(%__MODULE__{ref: ref}, steps) when is_integer(steps) and steps >= 0,
    do: Native.undo_set_max_undo_steps(ref, steps)

  @doc "Sets the interval in milliseconds within which consecutive commits merge into one step."
  @spec set_merge_interval(t(), integer()) :: :ok
  def set_merge_interval(%__MODULE__{ref: ref}, ms) when is_integer(ms),
    do: Native.undo_set_merge_interval(ref, ms)

  @doc "Commits whose origin starts with `prefix` are not recorded as undo steps."
  @spec add_exclude_origin_prefix(t(), String.t()) :: :ok
  def add_exclude_origin_prefix(%__MODULE__{ref: ref}, prefix) when is_binary(prefix),
    do: Native.undo_add_exclude_origin_prefix(ref, prefix)

  @doc "Starts a group: all following changes merge into a single undo step until `group_end/1`."
  @spec group_start(t()) :: :ok | {:error, Lorax.Error.t()}
  def group_start(%__MODULE__{ref: ref}), do: unit(Native.undo_group_start(ref))

  @doc "Ends the current group."
  @spec group_end(t()) :: :ok
  def group_end(%__MODULE__{ref: ref}), do: Native.undo_group_end(ref)

  @doc "Empties the undo and redo stacks."
  @spec clear(t()) :: :ok
  def clear(%__MODULE__{ref: ref}), do: Native.undo_clear(ref)

  @doc "Stops recording local edits (imports are still tracked)."
  @spec pause(t()) :: :ok
  def pause(%__MODULE__{ref: ref}), do: Native.undo_pause(ref)

  @doc "Resumes recording after `pause/1`."
  @spec resume(t()) :: :ok
  def resume(%__MODULE__{ref: ref}), do: Native.undo_resume(ref)

  @doc "Whether the manager is paused."
  @spec paused?(t()) :: boolean()
  def paused?(%__MODULE__{ref: ref}), do: Native.undo_is_paused(ref)

  defp unit({:ok, :ok}), do: :ok
  defp unit({:error, _} = error), do: error

  defp bang({:ok, value}), do: value
  defp bang({:error, error}), do: raise(error)
end
