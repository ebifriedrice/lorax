defmodule Lorax.Native.Memory do
  @moduledoc false

  defmacro __using__(_opts) do
    quote do
      def set_copy_threshold(_bytes), do: :erlang.nif_error(:nif_not_loaded)
    end
  end
end
