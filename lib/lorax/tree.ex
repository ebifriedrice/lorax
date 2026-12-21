defmodule Lorax.Tree do
  @moduledoc """
  A handle to a Loro tree container: a forest of nodes with movable subtrees.

  Obtain one from a document (for example `Lorax.Doc.get_tree/2`) or from another container.

  Nodes are identified by a tree id, a `{peer, counter}` tuple. A parent is a tree id, or `nil`
  for the root level. Moves that would create a cycle are rejected with an error of kind
  `:tree`. Every node owns a metadata map, reachable through `meta/2`.

  Ordering among siblings uses fractional indexes, which are enabled by default. The
  positional operations `create_at/3`, `move_to/4`, `move_before/3` and `move_after/3` fail
  with kind `:tree` after `disable_fractional_index/1`; `enable_fractional_index/2` turns
  them back on.
  """

  alias Lorax.Native

  defstruct [:ref, :id]

  @typedoc "A handle to a tree container; `:id` is the container id."
  @type t :: %__MODULE__{ref: reference(), id: String.t()}
  @typedoc "A node id, `{peer_id, counter}`."
  @type tree_id :: {non_neg_integer(), integer()}
  @typedoc "A parent: a node id, or `nil` for the root level."
  @type parent :: tree_id() | nil
  @typedoc "A node with its parent, sibling index and fractional index."
  @type node_info :: %{
          id: tree_id(),
          parent: parent(),
          index: non_neg_integer(),
          fractional_index: String.t()
        }
  @typedoc "Result of a function that returns a value."
  @type result(value) :: {:ok, value} | {:error, Lorax.Error.t()}

  defimpl Inspect do
    def inspect(%{id: id}, _opts), do: "#Lorax.Tree<#{id}>"
  end

  @doc "Creates a node under `parent` (`nil` for the root level) and returns its id."
  @spec create(t(), parent()) :: result(tree_id())
  def create(%__MODULE__{ref: ref}, parent), do: Native.tree_create(ref, parent)

  @doc "Like `create/2`, raising on failure."
  @spec create!(t(), parent()) :: tree_id()
  def create!(tree, parent), do: bang(create(tree, parent))

  @doc "Creates a node under `parent` at sibling position `index`. Needs fractional indexes enabled."
  @spec create_at(t(), parent(), non_neg_integer()) :: result(tree_id())
  def create_at(%__MODULE__{ref: ref}, parent, index) when is_integer(index) and index >= 0,
    do: Native.tree_create_at(ref, parent, index)

  @doc "Like `create_at/3`, raising on failure."
  @spec create_at!(t(), parent(), non_neg_integer()) :: tree_id()
  def create_at!(tree, parent, index), do: bang(create_at(tree, parent, index))

  @doc "Moves `target` under `parent`. Fails with kind `:tree` if this would create a cycle."
  @spec move(t(), tree_id(), parent()) :: :ok | {:error, Lorax.Error.t()}
  def move(%__MODULE__{ref: ref}, target, parent),
    do: unit(Native.tree_move(ref, target, parent))

  @doc "Like `move/3`, raising on failure."
  @spec move!(t(), tree_id(), parent()) :: :ok
  def move!(tree, target, parent), do: bang(move(tree, target, parent))

  @doc "Moves `target` under `parent` at sibling position `index`. Needs fractional indexes enabled."
  @spec move_to(t(), tree_id(), parent(), non_neg_integer()) :: :ok | {:error, Lorax.Error.t()}
  def move_to(%__MODULE__{ref: ref}, target, parent, index)
      when is_integer(index) and index >= 0,
      do: unit(Native.tree_move_to(ref, target, parent, index))

  @doc "Like `move_to/4`, raising on failure."
  @spec move_to!(t(), tree_id(), parent(), non_neg_integer()) :: :ok
  def move_to!(tree, target, parent, index), do: bang(move_to(tree, target, parent, index))

  @doc "Moves `target` to just before its sibling `before`. Needs fractional indexes enabled."
  @spec move_before(t(), tree_id(), tree_id()) :: :ok | {:error, Lorax.Error.t()}
  def move_before(%__MODULE__{ref: ref}, target, before),
    do: unit(Native.tree_move_before(ref, target, before))

  @doc "Like `move_before/3`, raising on failure."
  @spec move_before!(t(), tree_id(), tree_id()) :: :ok
  def move_before!(tree, target, before), do: bang(move_before(tree, target, before))

  @doc "Moves `target` to just after its sibling `after_id`. Needs fractional indexes enabled."
  @spec move_after(t(), tree_id(), tree_id()) :: :ok | {:error, Lorax.Error.t()}
  def move_after(%__MODULE__{ref: ref}, target, after_id),
    do: unit(Native.tree_move_after(ref, target, after_id))

  @doc "Like `move_after/3`, raising on failure."
  @spec move_after!(t(), tree_id(), tree_id()) :: :ok
  def move_after!(tree, target, after_id), do: bang(move_after(tree, target, after_id))

  @doc "Deletes `target` together with its subtree."
  @spec delete(t(), tree_id()) :: :ok | {:error, Lorax.Error.t()}
  def delete(%__MODULE__{ref: ref}, target), do: unit(Native.tree_delete(ref, target))

  @doc "Like `delete/2`, raising on failure."
  @spec delete!(t(), tree_id()) :: :ok
  def delete!(tree, target), do: bang(delete(tree, target))

  @doc "Returns the metadata map (a `Lorax.Map`) of `target`."
  @spec meta(t(), tree_id()) :: result(Lorax.Map.t())
  def meta(%__MODULE__{ref: ref}, target), do: Native.tree_meta(ref, target)

  @doc "Like `meta/2`, raising on failure."
  @spec meta!(t(), tree_id()) :: Lorax.Map.t()
  def meta!(tree, target), do: bang(meta(tree, target))

  @doc """
  Returns the parent of `target`: a tree id, `nil` for a root node, or `:deleted` for a
  deleted node. Fails with kind `:not_found` for an unknown node.
  """
  @spec parent(t(), tree_id()) :: result(parent() | :deleted)
  def parent(%__MODULE__{ref: ref}, target), do: Native.tree_parent(ref, target)

  @doc "Like `parent/2`, raising on failure."
  @spec parent!(t(), tree_id()) :: parent() | :deleted
  def parent!(tree, target), do: bang(parent(tree, target))

  @doc "Returns the ordered children of `parent` (`nil` for the root nodes)."
  @spec children(t(), parent()) :: result([tree_id()])
  def children(%__MODULE__{ref: ref}, parent), do: Native.tree_children(ref, parent)

  @doc "Like `children/2`, raising on failure."
  @spec children!(t(), parent()) :: [tree_id()]
  def children!(tree, parent), do: bang(children(tree, parent))

  @doc "Returns the ordered root nodes."
  @spec roots(t()) :: [tree_id()]
  def roots(%__MODULE__{ref: ref}), do: Native.tree_roots(ref)

  @doc "Returns the number of children of `parent` (`nil` for the root level)."
  @spec children_num(t(), parent()) :: result(non_neg_integer())
  def children_num(%__MODULE__{ref: ref}, parent), do: Native.tree_children_num(ref, parent)

  @doc "Like `children_num/2`, raising on failure."
  @spec children_num!(t(), parent()) :: non_neg_integer()
  def children_num!(tree, parent), do: bang(children_num(tree, parent))

  @doc "Returns whether `target` exists in the tree, including deleted nodes."
  @spec contains?(t(), tree_id()) :: boolean()
  def contains?(%__MODULE__{ref: ref}, target) do
    {:ok, result} = Native.tree_contains(ref, target)
    result
  end

  @doc "Returns whether `target` has been deleted. Fails with kind `:not_found` if unknown."
  @spec deleted?(t(), tree_id()) :: result(boolean())
  def deleted?(%__MODULE__{ref: ref}, target), do: Native.tree_is_deleted(ref, target)

  @doc "Like `deleted?/2`, raising on failure."
  @spec deleted!(t(), tree_id()) :: boolean()
  def deleted!(tree, target), do: bang(deleted?(tree, target))

  @doc """
  Returns all live nodes as maps with `:id`, `:parent`, `:index` (position among siblings)
  and `:fractional_index`.
  """
  @spec nodes(t()) :: result([node_info()])
  def nodes(%__MODULE__{ref: ref}), do: Native.tree_nodes(ref)

  @doc "Like `nodes/1`, raising on failure."
  @spec nodes!(t()) :: [node_info()]
  def nodes!(tree), do: bang(nodes(tree))

  @doc "Enables fractional indexes with the given `jitter` (0 disables randomisation)."
  @spec enable_fractional_index(t(), non_neg_integer()) :: :ok
  def enable_fractional_index(%__MODULE__{ref: ref}, jitter \\ 0)
      when is_integer(jitter) and jitter in 0..255,
      do: Native.tree_enable_fractional_index(ref, jitter)

  @doc "Disables fractional indexes."
  @spec disable_fractional_index(t()) :: :ok
  def disable_fractional_index(%__MODULE__{ref: ref}),
    do: Native.tree_disable_fractional_index(ref)

  @doc "Returns the fractional index of `target` as a hex string, or `nil` if it has none."
  @spec fractional_index(t(), tree_id()) :: result(String.t() | nil)
  def fractional_index(%__MODULE__{ref: ref}, target),
    do: Native.tree_fractional_index(ref, target)

  @doc "Returns the tree as nested plain data, including each node's metadata."
  @spec deep_value(t()) :: term()
  def deep_value(%__MODULE__{ref: ref}), do: Native.tree_deep_value(ref)

  defp unit({:ok, :ok}), do: :ok
  defp unit({:error, _} = error), do: error

  defp bang({:ok, value}), do: value
  defp bang(:ok), do: :ok
  defp bang({:error, %Lorax.Error{} = error}), do: raise(error)
end
