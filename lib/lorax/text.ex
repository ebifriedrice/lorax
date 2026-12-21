defmodule Lorax.Text do
  @moduledoc """
  A handle to a Loro rich text container.

  Obtain one from a document (for example `Lorax.Doc.get_text/2`) or from another container.

  ## Positions

  Unless a function says otherwise, positions and lengths count Unicode code points (what
  `String.length/1` counts for most text, and what Elixir's `String.codepoints/1` yields),
  not bytes and not UTF-16 units. Functions with a `_utf8` or `_utf16` suffix, and `length/2`
  with a unit, address the text in those coordinate systems instead. Out-of-range positions
  return `{:error, %Lorax.Error{kind: :out_of_bound}}`.

  ## Rich text

  Marks (`mark/5`) attach key/value styles to a range. How a style grows when text is typed at
  its edges is configured per document with `configure_styles/2`, and has to be configured
  before the mark is created. Marked text shows up as `:attributes` in `to_delta/1`.

  ## Binaries

  `to_string/1` returns a resource binary backed by native memory when the text is 64 bytes or
  longer. See [Zero copy across the NIF boundary](zero_copy_across_the_nif_boundary.md).

  ## Delta format

  `to_delta/1` and `apply_delta/2` use a list of maps following the Quill delta format:

      [%{insert: "Hello", attributes: %{"bold" => true}}, %{insert: " world"}]
      [%{retain: 5}, %{delete: 1}, %{insert: "!"}]

  The `:attributes` key is omitted when there are none. See
  [How to edit rich text](edit_rich_text.md) for recipes.

      iex> doc = Lorax.Doc.new()
      iex> {:ok, text} = Lorax.Doc.get_text(doc, "t")
      iex> :ok = Lorax.Text.insert(text, 0, "Hello")
      iex> Lorax.Text.to_string(text)
      "Hello"
  """

  import Kernel, except: [length: 1, to_string: 1]

  alias Lorax.{Cursor, Native}

  defstruct [:ref, :id]

  @typedoc "A handle to a text container; `:id` is the container id."
  @type t :: %__MODULE__{ref: reference(), id: String.t()}
  @typedoc "The coordinate system of a position: code points, UTF-8 bytes or UTF-16 units."
  @type unit :: :unicode | :utf8 | :utf16
  @typedoc "Which side of its anchor a cursor sticks to."
  @type side :: :left | :middle | :right
  @typedoc "How a mark grows when text is inserted at its boundaries."
  @type expand :: :after | :before | :both | :none
  @typedoc "An item of a Quill-style delta."
  @type delta_op ::
          %{required(:insert) => String.t(), optional(:attributes) => map()}
          | %{required(:retain) => non_neg_integer(), optional(:attributes) => map()}
          | %{required(:delete) => non_neg_integer()}
  @typedoc "Result of a function without a value."
  @type result :: :ok | {:error, Lorax.Error.t()}

  defimpl Inspect do
    def inspect(%{id: id}, _opts), do: "#Lorax.Text<#{id}>"
  end

  defimpl String.Chars do
    def to_string(text), do: Lorax.Text.to_string(text)
  end

  @doc """
  Configures how marks with the given keys expand when text is inserted at their boundaries.

  Takes a map from style key to `:after` (the default for unconfigured keys), `:before`,
  `:both` or `:none`. The configuration applies to every text container of `doc`.

      Lorax.Text.configure_styles(doc, %{"bold" => :after, "link" => :none})
  """
  @spec configure_styles(Lorax.Doc.t(), %{optional(String.t()) => expand()}) :: result()
  def configure_styles(%Lorax.Doc{ref: ref}, styles) when is_map(styles),
    do: unit(Native.text_config_styles(ref, styles))

  @doc "Same as `configure_styles/2` but raises `Lorax.Error` on failure."
  @spec configure_styles!(Lorax.Doc.t(), map()) :: :ok
  def configure_styles!(doc, styles), do: bang(configure_styles(doc, styles))

  @doc """
  Returns the text content as a string. Zero copy for large texts.
  """
  @spec to_string(t()) :: String.t()
  def to_string(%__MODULE__{ref: ref}), do: Native.text_to_string(ref)

  @doc "Inserts `string` at the code point position `pos`."
  @spec insert(t(), non_neg_integer(), String.t()) :: result()
  def insert(%__MODULE__{ref: ref}, pos, string) when is_integer(pos) and is_binary(string),
    do: unit(Native.text_insert(ref, pos, string))

  @doc "Same as `insert/3` but raises `Lorax.Error` on failure."
  @spec insert!(t(), non_neg_integer(), String.t()) :: :ok
  def insert!(text, pos, string), do: bang(insert(text, pos, string))

  @doc "Inserts `string` at the UTF-8 byte offset `pos`."
  @spec insert_utf8(t(), non_neg_integer(), String.t()) :: result()
  def insert_utf8(%__MODULE__{ref: ref}, pos, string)
      when is_integer(pos) and is_binary(string),
      do: unit(Native.text_insert_utf8(ref, pos, string))

  @doc "Same as `insert_utf8/3` but raises `Lorax.Error` on failure."
  @spec insert_utf8!(t(), non_neg_integer(), String.t()) :: :ok
  def insert_utf8!(text, pos, string), do: bang(insert_utf8(text, pos, string))

  @doc "Inserts `string` at the UTF-16 code unit offset `pos`."
  @spec insert_utf16(t(), non_neg_integer(), String.t()) :: result()
  def insert_utf16(%__MODULE__{ref: ref}, pos, string)
      when is_integer(pos) and is_binary(string),
      do: unit(Native.text_insert_utf16(ref, pos, string))

  @doc "Deletes `len` code points starting at code point position `pos`."
  @spec delete(t(), non_neg_integer(), non_neg_integer()) :: result()
  def delete(%__MODULE__{ref: ref}, pos, len) when is_integer(pos) and is_integer(len),
    do: unit(Native.text_delete(ref, pos, len))

  @doc "Same as `delete/3` but raises `Lorax.Error` on failure."
  @spec delete!(t(), non_neg_integer(), non_neg_integer()) :: :ok
  def delete!(text, pos, len), do: bang(delete(text, pos, len))

  @doc "Deletes `len` bytes starting at UTF-8 byte offset `pos`."
  @spec delete_utf8(t(), non_neg_integer(), non_neg_integer()) :: result()
  def delete_utf8(%__MODULE__{ref: ref}, pos, len) when is_integer(pos) and is_integer(len),
    do: unit(Native.text_delete_utf8(ref, pos, len))

  @doc "Same as `delete_utf8/3` but raises `Lorax.Error` on failure."
  @spec delete_utf8!(t(), non_neg_integer(), non_neg_integer()) :: :ok
  def delete_utf8!(text, pos, len), do: bang(delete_utf8(text, pos, len))

  @doc "Deletes `len` UTF-16 code units starting at offset `pos`."
  @spec delete_utf16(t(), non_neg_integer(), non_neg_integer()) :: result()
  def delete_utf16(%__MODULE__{ref: ref}, pos, len) when is_integer(pos) and is_integer(len),
    do: unit(Native.text_delete_utf16(ref, pos, len))

  @doc """
  Replaces `len` code points at `pos` with `string` and returns the deleted text.
  """
  @spec splice(t(), non_neg_integer(), non_neg_integer(), String.t()) ::
          {:ok, String.t()} | {:error, Lorax.Error.t()}
  def splice(%__MODULE__{ref: ref}, pos, len, string)
      when is_integer(pos) and is_integer(len) and is_binary(string),
      do: Native.text_splice(ref, pos, len, string)

  @doc "Same as `splice/4` but raises `Lorax.Error` on failure."
  @spec splice!(t(), non_neg_integer(), non_neg_integer(), String.t()) :: String.t()
  def splice!(text, pos, len, string), do: bang(splice(text, pos, len, string))

  @doc "Returns the text between the code point positions `start` and `stop` (exclusive)."
  @spec slice(t(), non_neg_integer(), non_neg_integer()) ::
          {:ok, String.t()} | {:error, Lorax.Error.t()}
  def slice(%__MODULE__{ref: ref}, start, stop) when is_integer(start) and is_integer(stop),
    do: Native.text_slice(ref, start, stop)

  @doc "Same as `slice/3` but raises `Lorax.Error` on failure."
  @spec slice!(t(), non_neg_integer(), non_neg_integer()) :: String.t()
  def slice!(text, start, stop), do: bang(slice(text, start, stop))

  @doc "Returns the character (as a one code point string) at code point position `pos`."
  @spec char_at(t(), non_neg_integer()) :: {:ok, String.t()} | {:error, Lorax.Error.t()}
  def char_at(%__MODULE__{ref: ref}, pos) when is_integer(pos),
    do: Native.text_char_at(ref, pos)

  @doc "Same as `char_at/2` but raises `Lorax.Error` on failure."
  @spec char_at!(t(), non_neg_integer()) :: String.t()
  def char_at!(text, pos), do: bang(char_at(text, pos))

  @doc """
  Returns the length of the text in the given `unit`: `:unicode` code points (the default),
  `:utf8` bytes or `:utf16` code units. The unit may also be passed as `unit: unit`.
  """
  @spec length(t(), unit() | [unit: unit()]) :: non_neg_integer()
  def length(text, unit \\ :unicode)

  def length(%__MODULE__{} = text, opts) when is_list(opts),
    do: length(text, Keyword.get(opts, :unit, :unicode))

  def length(%__MODULE__{ref: ref}, unit) when unit in [:unicode, :utf8, :utf16] do
    {:ok, len} = Native.text_len(ref, unit)
    len
  end

  @doc "Returns `true` when the text is empty."
  @spec empty?(t()) :: boolean()
  def empty?(%__MODULE__{ref: ref}), do: Native.text_is_empty(ref)

  @doc """
  Marks the code point range `start..stop` (exclusive end) with `key` set to `value`.

  The value may be any Loro value (`true`, a string, a map, ...). See `configure_styles/2` for
  how the mark expands at its boundaries.
  """
  @spec mark(t(), non_neg_integer(), non_neg_integer(), String.t(), term()) :: result()
  def mark(%__MODULE__{ref: ref}, start, stop, key, value)
      when is_integer(start) and is_integer(stop) and is_binary(key),
      do: unit(Native.text_mark(ref, start, stop, key, value))

  @doc "Same as `mark/5` but raises `Lorax.Error` on failure."
  @spec mark!(t(), non_neg_integer(), non_neg_integer(), String.t(), term()) :: :ok
  def mark!(text, start, stop, key, value), do: bang(mark(text, start, stop, key, value))

  @doc "Removes the mark `key` from the code point range `start..stop` (exclusive end)."
  @spec unmark(t(), non_neg_integer(), non_neg_integer(), String.t()) :: result()
  def unmark(%__MODULE__{ref: ref}, start, stop, key)
      when is_integer(start) and is_integer(stop) and is_binary(key),
      do: unit(Native.text_unmark(ref, start, stop, key))

  @doc "Same as `unmark/4` but raises `Lorax.Error` on failure."
  @spec unmark!(t(), non_neg_integer(), non_neg_integer(), String.t()) :: :ok
  def unmark!(text, start, stop, key), do: bang(unmark(text, start, stop, key))

  @doc """
  Returns the content as a list of delta operations, with marks as `:attributes`.
  """
  @spec to_delta(t()) :: [delta_op()]
  def to_delta(%__MODULE__{ref: ref}), do: Native.text_to_delta(ref)

  @doc """
  Applies a delta (`[%{insert: ..}, %{retain: n}, %{delete: n}]`, optionally with
  `:attributes`) to the text. Retain and delete counts are in code points.
  """
  @spec apply_delta(t(), [delta_op()]) :: result()
  def apply_delta(%__MODULE__{ref: ref}, delta) when is_list(delta),
    do: unit(Native.text_apply_delta(ref, delta))

  @doc "Same as `apply_delta/2` but raises `Lorax.Error` on failure."
  @spec apply_delta!(t(), [delta_op()]) :: :ok
  def apply_delta!(text, delta), do: bang(apply_delta(text, delta))

  @doc """
  Makes the text equal to `new_text` by computing a minimal diff (Myers) and applying it as
  insertions and deletions, so concurrent edits merge better than a wholesale replace.
  """
  @spec update(t(), String.t()) :: result()
  def update(%__MODULE__{ref: ref}, new_text) when is_binary(new_text),
    do: unit(Native.text_update(ref, new_text))

  @doc "Same as `update/2` but raises `Lorax.Error` on failure."
  @spec update!(t(), String.t()) :: :ok
  def update!(text, new_text), do: bang(update(text, new_text))

  @doc "Like `update/2` but diffs line by line: faster, less precise."
  @spec update_by_line(t(), String.t()) :: result()
  def update_by_line(%__MODULE__{ref: ref}, new_text) when is_binary(new_text),
    do: unit(Native.text_update_by_line(ref, new_text))

  @doc "Same as `update_by_line/2` but raises `Lorax.Error` on failure."
  @spec update_by_line!(t(), String.t()) :: :ok
  def update_by_line!(text, new_text), do: bang(update_by_line(text, new_text))

  @doc """
  Returns the rich text content as a Loro value (a list of `%{"insert" => .., "attributes" => ..}`
  maps with string keys).
  """
  @spec get_richtext_value(t()) :: term()
  def get_richtext_value(%__MODULE__{ref: ref}), do: Native.text_get_richtext_value(ref)

  @doc """
  Returns a stable cursor for the code point position `pos`, or `nil` if none can be made.

  `side` says which neighbour the cursor sticks to when concurrent edits happen at the
  position: `:left`, `:middle` (default) or `:right`.
  """
  @spec get_cursor(t(), non_neg_integer(), side()) :: Cursor.t() | nil
  def get_cursor(%__MODULE__{ref: ref}, pos, side \\ :middle)
      when is_integer(pos) and side in [:left, :middle, :right] do
    case Native.text_get_cursor(ref, pos, side) do
      {:ok, nil} -> nil
      {:ok, bytes} -> %Cursor{bytes: bytes}
    end
  end

  @doc """
  Converts `index` from one coordinate system to another (`:unicode`, `:utf8` or `:utf16`).
  Returns `nil` if the index does not lie on a character boundary or is out of range.
  """
  @spec convert_pos(t(), non_neg_integer(), unit(), unit()) :: non_neg_integer() | nil
  def convert_pos(%__MODULE__{ref: ref}, index, from, to)
      when is_integer(index) and from in [:unicode, :utf8, :utf16] and
             to in [:unicode, :utf8, :utf16] do
    {:ok, value} = Native.text_convert_pos(ref, index, from, to)
    value
  end

  defp unit({:ok, :ok}), do: :ok
  defp unit({:error, _} = error), do: error

  defp bang(:ok), do: :ok
  defp bang({:ok, value}), do: value
  defp bang({:error, %Lorax.Error{} = error}), do: raise(error)
end
