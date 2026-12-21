defmodule Lorax.Cursor do
  @moduledoc """
  A stable position inside a list, movable list or text container, held in Loro's
  binary cursor encoding so it can be stored or sent between peers as-is.
  """

  @enforce_keys [:bytes]
  defstruct [:bytes]

  @type t :: %__MODULE__{bytes: binary()}
  @type side :: :left | :middle | :right
  @type info :: %{
          container: String.t(),
          id: {non_neg_integer(), integer()} | nil,
          side: side()
        }

  alias Lorax.Native

  @doc """
  Wraps encoded cursor bytes, validating them.

  The bytes are the cursor's wire format, so a cursor received from another peer can be
  turned back into a struct here.
  """
  @spec from_bytes(binary()) :: {:ok, t()} | {:error, Lorax.Error.t()}
  def from_bytes(bytes) when is_binary(bytes) do
    with {:ok, _info} <- Native.cursor_decode(bytes), do: {:ok, %__MODULE__{bytes: bytes}}
  end

  @doc "Like `from_bytes/1`, raising `Lorax.Error` on invalid bytes."
  @spec from_bytes!(binary()) :: t()
  def from_bytes!(bytes) do
    case from_bytes(bytes) do
      {:ok, cursor} -> cursor
      {:error, error} -> raise error
    end
  end

  @doc "Returns the binary encoding of the cursor (the struct's own bytes)."
  @spec encode(t()) :: binary()
  def encode(%__MODULE__{bytes: bytes}), do: bytes

  @doc "Decodes the cursor, returning its container id, anchor operation id and side."
  @spec decode(t() | binary()) :: {:ok, info()} | {:error, Lorax.Error.t()}
  def decode(%__MODULE__{bytes: bytes}), do: decode(bytes)
  def decode(bytes) when is_binary(bytes), do: Native.cursor_decode(bytes)

  @doc "Like `decode/1`, raising `Lorax.Error` on failure."
  @spec decode!(t() | binary()) :: info()
  def decode!(cursor) do
    case decode(cursor) do
      {:ok, info} -> info
      {:error, error} -> raise error
    end
  end
end
