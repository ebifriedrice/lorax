defmodule Lorax.Native.Ephemeral do
  @moduledoc false

  defmacro __using__(_opts) do
    quote do
      def ephemeral_new(_timeout_ms), do: :erlang.nif_error(:nif_not_loaded)
      def ephemeral_set(_store, _key, _value), do: :erlang.nif_error(:nif_not_loaded)
      def ephemeral_get(_store, _key), do: :erlang.nif_error(:nif_not_loaded)
      def ephemeral_delete(_store, _key), do: :erlang.nif_error(:nif_not_loaded)
      def ephemeral_keys(_store), do: :erlang.nif_error(:nif_not_loaded)
      def ephemeral_get_all_states(_store), do: :erlang.nif_error(:nif_not_loaded)
      def ephemeral_encode(_store, _key), do: :erlang.nif_error(:nif_not_loaded)
      def ephemeral_encode_all(_store), do: :erlang.nif_error(:nif_not_loaded)
      def ephemeral_apply(_store, _bytes), do: :erlang.nif_error(:nif_not_loaded)
      def ephemeral_remove_outdated(_store), do: :erlang.nif_error(:nif_not_loaded)
    end
  end
end
