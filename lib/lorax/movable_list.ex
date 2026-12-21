defmodule Lorax.MovableList do
  @moduledoc """
  A handle to a Loro movable list container.

  Obtain one from a document (`Lorax.Doc.get_movable_list/2`) or from another container.

  Besides the editing functions of `Lorax.List`, elements can be replaced in place (`set/3`)
  and moved (`move/3`) without losing their identity under concurrent edits.

  Positions are zero-based. Values may be `nil`, booleans, integers, floats, strings,
  `{:binary, bytes}`, lists and maps with string keys; nested containers are created with the
  `*_container` functions and returned as container structs.

  The struct implements `Enumerable` over a snapshot of the list's elements (nested
  containers appear as `{:container_id, id}`).
  """

  alias Lorax.Native

  defstruct [:ref, :id]

  @typedoc "A handle to a movable list container; `:id` is the container id."
  @type t :: %__MODULE__{ref: reference(), id: String.t()}
  @typedoc "The kind of a container to create inside a list."
  @type container_kind :: :map | :list | :movable_list | :text | :tree | :counter
  @typedoc "Which side of its anchor a cursor sticks to."
  @type side :: :left | :middle | :right
  @typedoc "Result of a function that returns a value."
  @type result(value) :: {:ok, value} | {:error, Lorax.Error.t()}

  defimpl Inspect do
    def inspect(%{id: id}, _opts), do: "#Lorax.MovableList<#{id}>"
  end

  defimpl Enumerable do
    def count(list), do: {:ok, Lorax.MovableList.size(list)}
    def member?(_list, _element), do: {:error, __MODULE__}
    def slice(_list), do: {:error, __MODULE__}

    def reduce(list, acc, fun),
      do: Enumerable.List.reduce(Lorax.MovableList.to_list(list), acc, fun)
  end

  @doc "Inserts `value` at `pos`, shifting later elements."
  @spec insert(t(), non_neg_integer(), term()) :: :ok | {:error, Lorax.Error.t()}
  def insert(%__MODULE__{ref: ref}, pos, value) when is_integer(pos) and pos >= 0,
    do: unit(Native.movable_list_insert(ref, pos, value))

  @doc "Like `insert/3` but raises `Lorax.Error` on failure."
  @spec insert!(t(), non_neg_integer(), term()) :: :ok
  def insert!(list, pos, value), do: bang(insert(list, pos, value))

  @doc "Appends `value` at the end."
  @spec push(t(), term()) :: :ok | {:error, Lorax.Error.t()}
  def push(%__MODULE__{ref: ref}, value), do: unit(Native.movable_list_push(ref, value))

  @doc "Like `push/2` but raises `Lorax.Error` on failure."
  @spec push!(t(), term()) :: :ok
  def push!(list, value), do: bang(push(list, value))

  @doc "Deletes `len` elements starting at `pos` (default 1 element)."
  @spec delete(t(), non_neg_integer(), non_neg_integer()) :: :ok | {:error, Lorax.Error.t()}
  def delete(%__MODULE__{ref: ref}, pos, len \\ 1)
      when is_integer(pos) and pos >= 0 and is_integer(len) and len >= 0,
      do: unit(Native.movable_list_delete(ref, pos, len))

  @doc "Like `delete/3` but raises `Lorax.Error` on failure."
  @spec delete!(t(), non_neg_integer(), non_neg_integer()) :: :ok
  def delete!(list, pos, len \\ 1), do: bang(delete(list, pos, len))

  @doc "Returns the value or container at `pos`, or `nil` if out of range."
  @spec get(t(), non_neg_integer()) :: term()
  def get(%__MODULE__{ref: ref}, pos) when is_integer(pos) and pos >= 0,
    do: Native.movable_list_get(ref, pos)

  @doc "Removes and returns the last element, or `nil` if the list is empty."
  @spec pop(t()) :: result(term())
  def pop(%__MODULE__{ref: ref}), do: Native.movable_list_pop(ref)

  @doc "Like `pop/1` but returns the element or raises `Lorax.Error`."
  @spec pop!(t()) :: term()
  def pop!(list), do: bang(pop(list))

  @doc "Inserts a new container of `kind` at `pos` and returns it."
  @spec insert_container(t(), non_neg_integer(), container_kind()) :: result(struct())
  def insert_container(%__MODULE__{ref: ref}, pos, kind)
      when is_integer(pos) and pos >= 0 and is_atom(kind),
      do: Native.movable_list_insert_container(ref, pos, kind)

  @doc "Like `insert_container/3` but returns the container or raises `Lorax.Error`."
  @spec insert_container!(t(), non_neg_integer(), container_kind()) :: struct()
  def insert_container!(list, pos, kind), do: bang(insert_container(list, pos, kind))

  @doc "Appends a new container of `kind` and returns it."
  @spec push_container(t(), container_kind()) :: result(struct())
  def push_container(%__MODULE__{ref: ref}, kind) when is_atom(kind),
    do: Native.movable_list_push_container(ref, kind)

  @doc "Like `push_container/2` but returns the container or raises `Lorax.Error`."
  @spec push_container!(t(), container_kind()) :: struct()
  def push_container!(list, kind), do: bang(push_container(list, kind))

  @doc "Replaces the element at `pos` with `value`."
  @spec set(t(), non_neg_integer(), term()) :: :ok | {:error, Lorax.Error.t()}
  def set(%__MODULE__{ref: ref}, pos, value) when is_integer(pos) and pos >= 0,
    do: unit(Native.movable_list_set(ref, pos, value))

  @doc "Like `set/3` but raises `Lorax.Error` on failure."
  @spec set!(t(), non_neg_integer(), term()) :: :ok
  def set!(list, pos, value), do: bang(set(list, pos, value))

  @doc "Moves the element at `from` so that it ends up at index `to`."
  @spec move(t(), non_neg_integer(), non_neg_integer()) :: :ok | {:error, Lorax.Error.t()}
  def move(%__MODULE__{ref: ref}, from, to)
      when is_integer(from) and from >= 0 and is_integer(to) and to >= 0,
      do: unit(Native.movable_list_move(ref, from, to))

  @doc "Like `move/3` but raises `Lorax.Error` on failure."
  @spec move!(t(), non_neg_integer(), non_neg_integer()) :: :ok
  def move!(list, from, to), do: bang(move(list, from, to))

  @doc "Replaces the element at `pos` with a new container of `kind` and returns it."
  @spec set_container(t(), non_neg_integer(), container_kind()) :: result(struct())
  def set_container(%__MODULE__{ref: ref}, pos, kind)
      when is_integer(pos) and pos >= 0 and is_atom(kind),
      do: Native.movable_list_set_container(ref, pos, kind)

  @doc "Like `set_container/3` but returns the container or raises `Lorax.Error`."
  @spec set_container!(t(), non_neg_integer(), container_kind()) :: struct()
  def set_container!(list, pos, kind), do: bang(set_container(list, pos, kind))

  @doc """
  Returns the elements as an Elixir list. Nested containers appear as
  `{:container_id, id}`; use `deep_value/1` to resolve them.
  """
  @spec to_list(t()) :: [term()]
  def to_list(%__MODULE__{ref: ref}), do: Native.movable_list_to_list(ref)

  @doc "Returns the elements with all nested containers resolved to plain values."
  @spec deep_value(t()) :: [term()]
  def deep_value(%__MODULE__{ref: ref}), do: Native.movable_list_deep_value(ref)

  @doc "Returns the number of elements."
  @spec size(t()) :: non_neg_integer()
  def size(%__MODULE__{ref: ref}), do: Native.movable_list_size(ref)

  @doc "Removes every element."
  @spec clear(t()) :: :ok | {:error, Lorax.Error.t()}
  def clear(%__MODULE__{ref: ref}), do: unit(Native.movable_list_clear(ref))

  @doc "Like `clear/1` but raises `Lorax.Error` on failure."
  @spec clear!(t()) :: :ok
  def clear!(list), do: bang(clear(list))

  @doc """
  Returns a stable `Lorax.Cursor` anchored at `pos`, or `nil` when Loro cannot anchor one
  (for example the position is out of range). `side` selects which neighbour the cursor
  sticks to.
  """
  @spec get_cursor(t(), non_neg_integer(), side()) :: Lorax.Cursor.t() | nil
  def get_cursor(%__MODULE__{ref: ref}, pos, side \\ :middle)
      when is_integer(pos) and pos >= 0 and side in [:left, :middle, :right] do
    case Native.movable_list_get_cursor(ref, pos, side) do
      {:ok, nil} -> nil
      {:ok, bytes} -> %Lorax.Cursor{bytes: bytes}
    end
  end

  @doc """
  Returns the stable element id `{peer, lamport}` of the slot at `pos` (it survives moves),
  or `nil` if there is none.
  """
  @spec get_id_at(t(), non_neg_integer()) :: {non_neg_integer(), non_neg_integer()} | nil
  def get_id_at(%__MODULE__{ref: ref}, pos) when is_integer(pos) and pos >= 0,
    do: Native.movable_list_get_id_at(ref, pos)

  defp unit({:ok, :ok}), do: :ok
  defp unit({:error, _} = error), do: error

  defp bang(:ok), do: :ok
  defp bang({:ok, value}), do: value
  defp bang({:error, %Lorax.Error{} = error}), do: raise(error)
end
