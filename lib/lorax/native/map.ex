defmodule Lorax.Native.Map do
  @moduledoc false

  defmacro __using__(_opts) do
    quote do
      def map_put(_map, _key, _value), do: :erlang.nif_error(:nif_not_loaded)
      def map_get(_map, _key), do: :erlang.nif_error(:nif_not_loaded)
    end
  end
end
