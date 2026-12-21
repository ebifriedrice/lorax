defmodule Lorax.Native.Tree do
  @moduledoc false

  defmacro __using__(_opts) do
    quote do
      def tree_create(_tree, _parent), do: :erlang.nif_error(:nif_not_loaded)
      def tree_create_at(_tree, _parent, _index), do: :erlang.nif_error(:nif_not_loaded)
      def tree_move(_tree, _target, _parent), do: :erlang.nif_error(:nif_not_loaded)
      def tree_move_to(_tree, _target, _parent, _index), do: :erlang.nif_error(:nif_not_loaded)
      def tree_move_before(_tree, _target, _before), do: :erlang.nif_error(:nif_not_loaded)
      def tree_move_after(_tree, _target, _after), do: :erlang.nif_error(:nif_not_loaded)
      def tree_delete(_tree, _target), do: :erlang.nif_error(:nif_not_loaded)
      def tree_meta(_tree, _target), do: :erlang.nif_error(:nif_not_loaded)
      def tree_parent(_tree, _target), do: :erlang.nif_error(:nif_not_loaded)
      def tree_children(_tree, _parent), do: :erlang.nif_error(:nif_not_loaded)
      def tree_roots(_tree), do: :erlang.nif_error(:nif_not_loaded)
      def tree_children_num(_tree, _parent), do: :erlang.nif_error(:nif_not_loaded)
      def tree_contains(_tree, _target), do: :erlang.nif_error(:nif_not_loaded)
      def tree_is_deleted(_tree, _target), do: :erlang.nif_error(:nif_not_loaded)
      def tree_nodes(_tree), do: :erlang.nif_error(:nif_not_loaded)
      def tree_enable_fractional_index(_tree, _jitter), do: :erlang.nif_error(:nif_not_loaded)
      def tree_disable_fractional_index(_tree), do: :erlang.nif_error(:nif_not_loaded)
      def tree_fractional_index(_tree, _target), do: :erlang.nif_error(:nif_not_loaded)
      def tree_deep_value(_tree), do: :erlang.nif_error(:nif_not_loaded)
    end
  end
end
