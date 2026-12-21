defmodule Lorax.EphemeralStore do
  @moduledoc """
  A last-write-wins key-value store for transient data such as cursors and presence.

  Entries expire after the store's timeout without updates. Stores are synchronised by
  exchanging `encode/2` / `encode_all/1` payloads and feeding them to `apply/2`; the payload
  is read in place, without copying, and large encoded payloads reference Rust memory.
  Values use the same conversions as map values.
  """

  alias Lorax.Native

  defstruct [:ref]

  @type t :: %__MODULE__{ref: reference()}

  defimpl Inspect do
    def inspect(_store, _opts), do: "#Lorax.EphemeralStore<>"
  end

  @doc "Creates a store whose entries expire after `timeout_ms` milliseconds without updates."
  @spec new(non_neg_integer()) :: t()
  def new(timeout_ms) when is_integer(timeout_ms) and timeout_ms >= 0 do
    %__MODULE__{ref: Native.ephemeral_new(timeout_ms)}
  end

  @doc "Sets `key` to `value`."
  @spec set(t(), String.t(), term()) :: :ok | {:error, Lorax.Error.t()}
  def set(%__MODULE__{ref: ref}, key, value) when is_binary(key) do
    with {:ok, :ok} <- Native.ephemeral_set(ref, key, value), do: :ok
  end

  @doc "Like `set/3`, raising on failure."
  @spec set!(t(), String.t(), term()) :: :ok
  def set!(store, key, value) do
    case set(store, key, value) do
      :ok -> :ok
      {:error, error} -> raise error
    end
  end

  @doc "Returns the value at `key`, or `nil` if absent or expired."
  @spec get(t(), String.t()) :: term()
  def get(%__MODULE__{ref: ref}, key) when is_binary(key), do: Native.ephemeral_get(ref, key)

  @doc "Deletes `key`."
  @spec delete(t(), String.t()) :: :ok
  def delete(%__MODULE__{ref: ref}, key) when is_binary(key),
    do: Native.ephemeral_delete(ref, key)

  @doc "Lists the live keys."
  @spec keys(t()) :: [String.t()]
  def keys(%__MODULE__{ref: ref}), do: Native.ephemeral_keys(ref)

  @doc "Returns all live entries as a map."
  @spec get_all_states(t()) :: %{String.t() => term()}
  def get_all_states(%__MODULE__{ref: ref}), do: Native.ephemeral_get_all_states(ref)

  @doc "Encodes the entry for `key` so another store can `apply/2` it."
  @spec encode(t(), String.t()) :: binary()
  def encode(%__MODULE__{ref: ref}, key) when is_binary(key),
    do: Native.ephemeral_encode(ref, key)

  @doc "Encodes all live entries."
  @spec encode_all(t()) :: binary()
  def encode_all(%__MODULE__{ref: ref}), do: Native.ephemeral_encode_all(ref)

  @doc "Applies an encoded payload produced by `encode/2` or `encode_all/1`."
  @spec apply(t(), binary()) :: :ok | {:error, Lorax.Error.t()}
  def apply(%__MODULE__{ref: ref}, bytes) when is_binary(bytes) do
    with {:ok, :ok} <- Native.ephemeral_apply(ref, bytes), do: :ok
  end

  @doc "Like `apply/2`, raising on failure."
  @spec apply!(t(), binary()) :: :ok
  def apply!(store, bytes) do
    case __MODULE__.apply(store, bytes) do
      :ok -> :ok
      {:error, error} -> raise error
    end
  end

  @doc "Removes expired entries."
  @spec remove_outdated(t()) :: :ok
  def remove_outdated(%__MODULE__{ref: ref}), do: Native.ephemeral_remove_outdated(ref)
end
