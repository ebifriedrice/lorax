defmodule Lorax.Native.MovableList do
  @moduledoc false

  defmacro __using__(_opts) do
    quote do
      def movable_list_insert(_list, _pos, _value), do: :erlang.nif_error(:nif_not_loaded)
      def movable_list_push(_list, _value), do: :erlang.nif_error(:nif_not_loaded)
      def movable_list_delete(_list, _pos, _len), do: :erlang.nif_error(:nif_not_loaded)
      def movable_list_get(_list, _pos), do: :erlang.nif_error(:nif_not_loaded)
      def movable_list_pop(_list), do: :erlang.nif_error(:nif_not_loaded)
      def movable_list_set(_list, _pos, _value), do: :erlang.nif_error(:nif_not_loaded)
      def movable_list_move(_list, _from, _to), do: :erlang.nif_error(:nif_not_loaded)

      def movable_list_insert_container(_list, _pos, _kind),
        do: :erlang.nif_error(:nif_not_loaded)

      def movable_list_push_container(_list, _kind), do: :erlang.nif_error(:nif_not_loaded)

      def movable_list_set_container(_list, _pos, _kind),
        do: :erlang.nif_error(:nif_not_loaded)

      def movable_list_to_list(_list), do: :erlang.nif_error(:nif_not_loaded)
      def movable_list_deep_value(_list), do: :erlang.nif_error(:nif_not_loaded)
      def movable_list_size(_list), do: :erlang.nif_error(:nif_not_loaded)
      def movable_list_clear(_list), do: :erlang.nif_error(:nif_not_loaded)
      def movable_list_get_cursor(_list, _pos, _side), do: :erlang.nif_error(:nif_not_loaded)
      def movable_list_get_id_at(_list, _pos), do: :erlang.nif_error(:nif_not_loaded)
    end
  end
end
