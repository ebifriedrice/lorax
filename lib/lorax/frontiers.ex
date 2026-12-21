defmodule Lorax.Frontiers do
  @moduledoc """
  Helpers for frontiers, which are plain lists of `{peer_id, counter}` operation ids.

  Frontiers name a version of the document by the latest operation of each concurrent branch.
  Unlike in a version vector (see `Lorax.VersionVector`), `counter` here is the id of the last
  operation itself (inclusive). This module adds the binary encoding implemented by Loro.
  """

  alias Lorax.Native

  @typedoc "Frontiers: a list of `{peer_id, counter}` operation ids."
  @type t :: [{non_neg_integer(), integer()}]

  @doc """
  Encodes frontiers into Loro's binary format.

      iex> [{1, 2}] |> Lorax.Frontiers.encode() |> Lorax.Frontiers.decode!()
      [{1, 2}]
  """
  @spec encode(t()) :: binary()
  def encode(frontiers) when is_list(frontiers) do
    case Native.frontiers_encode(frontiers) do
      {:ok, bytes} -> bytes
      {:error, error} -> raise error
    end
  end

  @doc "Decodes frontiers from Loro's binary format."
  @spec decode(binary()) :: {:ok, t()} | {:error, Lorax.Error.t()}
  def decode(bytes) when is_binary(bytes), do: Native.frontiers_decode(bytes)

  @doc "Like `decode/1`, raising `Lorax.Error` on failure."
  @spec decode!(binary()) :: t()
  def decode!(bytes) do
    case decode(bytes) do
      {:ok, frontiers} -> frontiers
      {:error, error} -> raise error
    end
  end
end
