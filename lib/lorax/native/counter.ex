defmodule Lorax.Native.Counter do
  @moduledoc false

  defmacro __using__(_opts) do
    quote do
      def counter_increment(_counter, _amount), do: :erlang.nif_error(:nif_not_loaded)
      def counter_decrement(_counter, _amount), do: :erlang.nif_error(:nif_not_loaded)
      def counter_value(_counter), do: :erlang.nif_error(:nif_not_loaded)
    end
  end
end
