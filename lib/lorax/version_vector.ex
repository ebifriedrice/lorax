defmodule Lorax.VersionVector do
  @moduledoc """
  Helpers for version vectors, which are plain maps of `%{peer_id => counter}`.

  A version vector records, for each peer, how many operations of that peer are known. The
  `counter` is exclusive: `%{1 => 3}` means operations `1@0`, `1@1` and `1@2` are known. This
  module adds the binary encoding implemented by Loro, a causal comparison and set operations.
  Frontiers, the other way to name a version, are in `Lorax.Frontiers`; see
  [CRDTs and the Loro model in Lorax](crdts_and_the_loro_model.md) for the difference.
  """

  alias Lorax.Native

  @typedoc "A version vector `%{peer_id => counter}`."
  @type t :: %{non_neg_integer() => non_neg_integer()}

  @doc """
  Encodes a version vector into Loro's binary format.

      iex> %{1 => 3} |> Lorax.VersionVector.encode() |> Lorax.VersionVector.decode!()
      %{1 => 3}
  """
  @spec encode(t()) :: binary()
  def encode(vv) when is_map(vv) do
    case Native.vv_encode(vv) do
      {:ok, bytes} -> bytes
      {:error, error} -> raise error
    end
  end

  @doc "Decodes a version vector from Loro's binary format."
  @spec decode(binary()) :: {:ok, t()} | {:error, Lorax.Error.t()}
  def decode(bytes) when is_binary(bytes), do: Native.vv_decode(bytes)

  @doc "Like `decode/1`, raising `Lorax.Error` on failure."
  @spec decode!(binary()) :: t()
  def decode!(bytes) do
    case decode(bytes) do
      {:ok, vv} -> vv
      {:error, error} -> raise error
    end
  end

  @doc """
  Compares two version vectors causally.

  Returns `:eq` when equal, `:lt` when `a` is strictly included in `b`, `:gt` when `b` is
  strictly included in `a`, and `:concurrent` when each has operations the other lacks.

      iex> Lorax.VersionVector.compare(%{1 => 3}, %{1 => 5})
      :lt
      iex> Lorax.VersionVector.compare(%{1 => 3}, %{2 => 1})
      :concurrent
  """
  @spec compare(t(), t()) :: :lt | :eq | :gt | :concurrent
  def compare(a, b) do
    a_ahead? = Enum.any?(a, fn {peer, counter} -> counter > Map.get(b, peer, 0) end)
    b_ahead? = Enum.any?(b, fn {peer, counter} -> counter > Map.get(a, peer, 0) end)

    case {a_ahead?, b_ahead?} do
      {false, false} -> :eq
      {false, true} -> :lt
      {true, false} -> :gt
      {true, true} -> :concurrent
    end
  end

  @doc """
  Returns the least upper bound of two version vectors.

      iex> Lorax.VersionVector.merge(%{1 => 3, 2 => 1}, %{1 => 2, 3 => 4})
      %{1 => 3, 2 => 1, 3 => 4}
  """
  @spec merge(t(), t()) :: t()
  def merge(a, b), do: Map.merge(a, b, fn _peer, x, y -> max(x, y) end)

  @doc """
  Returns true when every operation known to `b` is also known to `a`.

      iex> Lorax.VersionVector.includes?(%{1 => 3}, %{1 => 2})
      true
  """
  @spec includes?(t(), t()) :: boolean()
  def includes?(a, b), do: compare(a, b) in [:gt, :eq]
end
