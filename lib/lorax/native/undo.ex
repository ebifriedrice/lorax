defmodule Lorax.Native.Undo do
  @moduledoc false

  defmacro __using__(_opts) do
    quote do
      def undo_new(_doc), do: :erlang.nif_error(:nif_not_loaded)
      def undo_undo(_undo), do: :erlang.nif_error(:nif_not_loaded)
      def undo_redo(_undo), do: :erlang.nif_error(:nif_not_loaded)
      def undo_can_undo(_undo), do: :erlang.nif_error(:nif_not_loaded)
      def undo_can_redo(_undo), do: :erlang.nif_error(:nif_not_loaded)
      def undo_undo_count(_undo), do: :erlang.nif_error(:nif_not_loaded)
      def undo_redo_count(_undo), do: :erlang.nif_error(:nif_not_loaded)
      def undo_record_new_checkpoint(_undo), do: :erlang.nif_error(:nif_not_loaded)
      def undo_set_max_undo_steps(_undo, _steps), do: :erlang.nif_error(:nif_not_loaded)
      def undo_set_merge_interval(_undo, _interval), do: :erlang.nif_error(:nif_not_loaded)
      def undo_add_exclude_origin_prefix(_undo, _prefix), do: :erlang.nif_error(:nif_not_loaded)
      def undo_group_start(_undo), do: :erlang.nif_error(:nif_not_loaded)
      def undo_group_end(_undo), do: :erlang.nif_error(:nif_not_loaded)
      def undo_clear(_undo), do: :erlang.nif_error(:nif_not_loaded)
      def undo_pause(_undo), do: :erlang.nif_error(:nif_not_loaded)
      def undo_resume(_undo), do: :erlang.nif_error(:nif_not_loaded)
      def undo_is_paused(_undo), do: :erlang.nif_error(:nif_not_loaded)
    end
  end
end
