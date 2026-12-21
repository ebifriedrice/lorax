defmodule Lorax.Native.Doc do
  @moduledoc false

  defmacro __using__(_opts) do
    quote do
      def doc_new(_peer_id), do: :erlang.nif_error(:nif_not_loaded)
      def doc_from_snapshot(_bytes, _budget), do: :erlang.nif_error(:nif_not_loaded)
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

      def doc_checkout(_doc, _frontiers), do: :erlang.nif_error(:nif_not_loaded)
      def doc_checkout_to_latest(_doc), do: :erlang.nif_error(:nif_not_loaded)
      def doc_attach(_doc), do: :erlang.nif_error(:nif_not_loaded)
      def doc_detach(_doc), do: :erlang.nif_error(:nif_not_loaded)
      def doc_is_detached(_doc), do: :erlang.nif_error(:nif_not_loaded)
      def doc_fork(_doc), do: :erlang.nif_error(:nif_not_loaded)
      def doc_fork_at(_doc, _frontiers), do: :erlang.nif_error(:nif_not_loaded)
      def doc_revert_to(_doc, _frontiers), do: :erlang.nif_error(:nif_not_loaded)
      def doc_diff(_doc, _from, _to), do: :erlang.nif_error(:nif_not_loaded)
      def doc_apply_diff(_doc, _diff), do: :erlang.nif_error(:nif_not_loaded)
      def doc_get_container(_doc, _id), do: :erlang.nif_error(:nif_not_loaded)
      def doc_get_by_path(_doc, _path), do: :erlang.nif_error(:nif_not_loaded)
      def doc_get_by_str_path(_doc, _path), do: :erlang.nif_error(:nif_not_loaded)
      def doc_jsonpath(_doc, _path), do: :erlang.nif_error(:nif_not_loaded)
      def doc_get_change(_doc, _id), do: :erlang.nif_error(:nif_not_loaded)
      def doc_len_ops(_doc), do: :erlang.nif_error(:nif_not_loaded)
      def doc_len_changes(_doc), do: :erlang.nif_error(:nif_not_loaded)
      def doc_is_shallow(_doc), do: :erlang.nif_error(:nif_not_loaded)
      def doc_shallow_since_vv(_doc), do: :erlang.nif_error(:nif_not_loaded)
      def doc_shallow_since_frontiers(_doc), do: :erlang.nif_error(:nif_not_loaded)
      def doc_set_record_timestamp(_doc, _record), do: :erlang.nif_error(:nif_not_loaded)
      def doc_set_change_merge_interval(_doc, _interval), do: :erlang.nif_error(:nif_not_loaded)
      def doc_set_next_commit_message(_doc, _message), do: :erlang.nif_error(:nif_not_loaded)
      def doc_set_next_commit_origin(_doc, _origin), do: :erlang.nif_error(:nif_not_loaded)
      def doc_export_json_updates(_doc, _start, _end), do: :erlang.nif_error(:nif_not_loaded)
      def doc_import_json_updates(_doc, _json), do: :erlang.nif_error(:nif_not_loaded)
      def doc_frontiers_to_vv(_doc, _frontiers), do: :erlang.nif_error(:nif_not_loaded)
      def doc_vv_to_frontiers(_doc, _vv), do: :erlang.nif_error(:nif_not_loaded)
      def doc_cmp_with_frontiers(_doc, _frontiers), do: :erlang.nif_error(:nif_not_loaded)
      def doc_compact_change_store(_doc), do: :erlang.nif_error(:nif_not_loaded)
      def doc_cursor_pos(_doc, _cursor), do: :erlang.nif_error(:nif_not_loaded)
    end
  end
end
