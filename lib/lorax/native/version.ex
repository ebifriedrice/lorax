defmodule Lorax.Native.Version do
  @moduledoc false

  defmacro __using__(_opts) do
    quote do
      def vv_encode(_vv), do: :erlang.nif_error(:nif_not_loaded)
      def vv_decode(_bytes), do: :erlang.nif_error(:nif_not_loaded)
      def frontiers_encode(_frontiers), do: :erlang.nif_error(:nif_not_loaded)
      def frontiers_decode(_bytes), do: :erlang.nif_error(:nif_not_loaded)
    end
  end
end
