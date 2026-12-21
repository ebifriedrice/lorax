defmodule Lorax.Native.Text do
  @moduledoc false

  defmacro __using__(_opts) do
    quote do
      def text_to_string(_text), do: :erlang.nif_error(:nif_not_loaded)
      def text_insert(_text, _pos, _s), do: :erlang.nif_error(:nif_not_loaded)
      def text_insert_utf8(_text, _pos, _s), do: :erlang.nif_error(:nif_not_loaded)
      def text_insert_utf16(_text, _pos, _s), do: :erlang.nif_error(:nif_not_loaded)
      def text_delete(_text, _pos, _len), do: :erlang.nif_error(:nif_not_loaded)
      def text_delete_utf8(_text, _pos, _len), do: :erlang.nif_error(:nif_not_loaded)
      def text_delete_utf16(_text, _pos, _len), do: :erlang.nif_error(:nif_not_loaded)
      def text_splice(_text, _pos, _len, _s), do: :erlang.nif_error(:nif_not_loaded)
      def text_slice(_text, _start, _end), do: :erlang.nif_error(:nif_not_loaded)
      def text_char_at(_text, _pos), do: :erlang.nif_error(:nif_not_loaded)
      def text_len(_text, _unit), do: :erlang.nif_error(:nif_not_loaded)
      def text_is_empty(_text), do: :erlang.nif_error(:nif_not_loaded)
      def text_mark(_text, _start, _end, _key, _value), do: :erlang.nif_error(:nif_not_loaded)
      def text_unmark(_text, _start, _end, _key), do: :erlang.nif_error(:nif_not_loaded)
      def text_to_delta(_text), do: :erlang.nif_error(:nif_not_loaded)
      def text_get_richtext_value(_text), do: :erlang.nif_error(:nif_not_loaded)
      def text_apply_delta(_text, _delta), do: :erlang.nif_error(:nif_not_loaded)
      def text_update(_text, _new_text), do: :erlang.nif_error(:nif_not_loaded)
      def text_update_by_line(_text, _new_text), do: :erlang.nif_error(:nif_not_loaded)
      def text_get_cursor(_text, _pos, _side), do: :erlang.nif_error(:nif_not_loaded)
      def text_convert_pos(_text, _index, _from, _to), do: :erlang.nif_error(:nif_not_loaded)
      def text_config_styles(_doc, _styles), do: :erlang.nif_error(:nif_not_loaded)
    end
  end
end
