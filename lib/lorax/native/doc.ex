defmodule Lorax.Native.Doc do
  @moduledoc false

  defmacro __using__(_opts) do
    quote do
      def doc_new(_peer_id), do: :erlang.nif_error(:nif_not_loaded)
      def doc_from_snapshot(_bytes), do: :erlang.nif_error(:nif_not_loaded)
      def doc_import(_doc, _bytes, _origin), do: :erlang.nif_error(:nif_not_loaded)
      def doc_import_batch(_doc, _blobs), do: :erlang.nif_error(:nif_not_loaded)
      def doc_export(_doc, _mode), do: :erlang.nif_error(:nif_not_loaded)

      def doc_commit(_doc, _message, _origin, _timestamp),
        do: :erlang.nif_error(:nif_not_loaded)

      def doc_peer_id(_doc), do: :erlang.nif_error(:nif_not_loaded)
      def doc_set_peer_id(_doc, _peer_id), do: :erlang.nif_error(:nif_not_loaded)
      def doc_oplog_vv(_doc), do: :erlang.nif_error(:nif_not_loaded)
      def doc_state_vv(_doc), do: :erlang.nif_error(:nif_not_loaded)
      def doc_oplog_frontiers(_doc), do: :erlang.nif_error(:nif_not_loaded)
      def doc_state_frontiers(_doc), do: :erlang.nif_error(:nif_not_loaded)
      def doc_get_map(_doc, _name), do: :erlang.nif_error(:nif_not_loaded)
      def doc_get_list(_doc, _name), do: :erlang.nif_error(:nif_not_loaded)
      def doc_get_movable_list(_doc, _name), do: :erlang.nif_error(:nif_not_loaded)
      def doc_get_text(_doc, _name), do: :erlang.nif_error(:nif_not_loaded)
      def doc_get_tree(_doc, _name), do: :erlang.nif_error(:nif_not_loaded)
      def doc_get_counter(_doc, _name), do: :erlang.nif_error(:nif_not_loaded)
      def doc_get_value(_doc), do: :erlang.nif_error(:nif_not_loaded)
      def doc_get_deep_value(_doc), do: :erlang.nif_error(:nif_not_loaded)
    end
  end
end
