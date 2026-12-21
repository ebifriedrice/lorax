defmodule Lorax.Native.Map do
  @moduledoc false

  defmacro __using__(_opts) do
    quote do
      def map_put(_map, _key, _value), do: :erlang.nif_error(:nif_not_loaded)
      def map_get(_map, _key), do: :erlang.nif_error(:nif_not_loaded)
      def map_has_key(_map, _key), do: :erlang.nif_error(:nif_not_loaded)
      def map_delete(_map, _key), do: :erlang.nif_error(:nif_not_loaded)
      def map_put_container(_map, _key, _kind), do: :erlang.nif_error(:nif_not_loaded)

      def map_get_or_create_container(_map, _key, _kind),
        do: :erlang.nif_error(:nif_not_loaded)

      def map_keys(_map), do: :erlang.nif_error(:nif_not_loaded)
      def map_values(_map), do: :erlang.nif_error(:nif_not_loaded)
      def map_size(_map), do: :erlang.nif_error(:nif_not_loaded)
      def map_to_map(_map), do: :erlang.nif_error(:nif_not_loaded)
      def map_deep_value(_map), do: :erlang.nif_error(:nif_not_loaded)
      def map_clear(_map), do: :erlang.nif_error(:nif_not_loaded)
    end
  end
end
