defmodule Lorax.Map do
  @moduledoc """
  A handle to a Loro map container.

  Obtain one from a document (`Lorax.Doc.get_map/2`) or from another container.
  """

  alias Lorax.Native

  defstruct [:ref, :id]

  @type t :: %__MODULE__{ref: reference(), id: String.t()}

  defimpl Inspect do
    def inspect(%{id: id}, _opts), do: "#Lorax.Map<#{id}>"
  end

  @doc """
  Sets `key` to `value`. Values may be `nil`, booleans, integers, floats, strings,
  `{:binary, bytes}`, lists and maps with string keys.
  """
  @spec put(t(), String.t(), term()) :: :ok | {:error, Lorax.Error.t()}
  def put(%__MODULE__{ref: ref}, key, value) when is_binary(key) do
    with {:ok, :ok} <- Native.map_put(ref, key, value), do: :ok
  end

  @doc "Returns the value at `key`, or `nil` if absent."
  @spec get(t(), String.t()) :: term()
  def get(%__MODULE__{ref: ref}, key) when is_binary(key), do: Native.map_get(ref, key)
end
