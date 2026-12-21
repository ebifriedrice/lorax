defmodule Lorax.Native.Cursor do
  @moduledoc false

  defmacro __using__(_opts) do
    quote do
      def cursor_decode(_bytes), do: :erlang.nif_error(:nif_not_loaded)
    end
  end
end
