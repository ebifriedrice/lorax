defmodule Lorax.Native.Events do
  @moduledoc false

  defmacro __using__(_opts) do
    quote do
      def events_subscribe_root(_doc, _pid), do: :erlang.nif_error(:nif_not_loaded)

      def events_subscribe_container(_doc, _container_id, _pid),
        do: :erlang.nif_error(:nif_not_loaded)

      def events_subscribe_local_update(_doc, _pid), do: :erlang.nif_error(:nif_not_loaded)
      def events_subscribe_handle(_handle, _pid), do: :erlang.nif_error(:nif_not_loaded)
      def events_subscribe_jsonpath(_doc, _path, _pid), do: :erlang.nif_error(:nif_not_loaded)
      def events_subscribe_ephemeral(_store, _pid), do: :erlang.nif_error(:nif_not_loaded)

      def events_subscribe_ephemeral_local_update(_store, _pid),
        do: :erlang.nif_error(:nif_not_loaded)

      def events_unsubscribe(_sub), do: :erlang.nif_error(:nif_not_loaded)
      def events_alive(_sub), do: :erlang.nif_error(:nif_not_loaded)
    end
  end
end
