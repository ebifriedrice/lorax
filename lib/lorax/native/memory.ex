defmodule Lorax.Native.Memory do
  @moduledoc false

  defmacro __using__(_opts) do
    quote do
      def set_copy_threshold(_bytes), do: :erlang.nif_error(:nif_not_loaded)

      def doc_set_memory_budget(_doc, _budget), do: :erlang.nif_error(:nif_not_loaded)
      def doc_memory_budget(_doc), do: :erlang.nif_error(:nif_not_loaded)
      def doc_memory_stats(_doc), do: :erlang.nif_error(:nif_not_loaded)
      def doc_take_spill_error(_doc), do: :erlang.nif_error(:nif_not_loaded)
      def doc_check_spill(_doc), do: :erlang.nif_error(:nif_not_loaded)
      def doc_reclaim_memory(_doc), do: :erlang.nif_error(:nif_not_loaded)
      def doc_reclaim_to_budget(_doc), do: :erlang.nif_error(:nif_not_loaded)
      def doc_free_history_cache(_doc), do: :erlang.nif_error(:nif_not_loaded)
      def doc_free_diff_calculator(_doc), do: :erlang.nif_error(:nif_not_loaded)
    end
  end
end
