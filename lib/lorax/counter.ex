defmodule Lorax.Counter do
  @moduledoc """
  A handle to a Loro counter container.

  Obtain one from a document (for example `Lorax.Doc.get_counter/2`) or from another container.
  Concurrent increments from different peers are summed when documents are merged. The value
  is a float, whatever the type of the amounts.

      iex> doc = Lorax.Doc.new()
      iex> counter = Lorax.Doc.get_counter!(doc, "likes")
      iex> :ok = Lorax.Counter.increment(counter, 2)
      iex> :ok = Lorax.Counter.decrement(counter, 1)
      iex> Lorax.Counter.value(counter)
      1.0
  """

  alias Lorax.Native

  defstruct [:ref, :id]

  @typedoc "A handle to a counter container; `:id` is the container id."
  @type t :: %__MODULE__{ref: reference(), id: String.t()}

  defimpl Inspect do
    def inspect(%{id: id}, _opts), do: "#Lorax.Counter<#{id}>"
  end

  @doc "Adds `amount` (an integer or float) to the counter."
  @spec increment(t(), number()) :: :ok | {:error, Lorax.Error.t()}
  def increment(%__MODULE__{ref: ref}, amount \\ 1) when is_number(amount),
    do: unit(Native.counter_increment(ref, amount))

  @doc "Same as `increment/2` but raises `Lorax.Error` on failure."
  @spec increment!(t(), number()) :: :ok
  def increment!(counter, amount \\ 1), do: bang(increment(counter, amount))

  @doc "Subtracts `amount` (an integer or float) from the counter."
  @spec decrement(t(), number()) :: :ok | {:error, Lorax.Error.t()}
  def decrement(%__MODULE__{ref: ref}, amount \\ 1) when is_number(amount),
    do: unit(Native.counter_decrement(ref, amount))

  @doc "Same as `decrement/2` but raises `Lorax.Error` on failure."
  @spec decrement!(t(), number()) :: :ok
  def decrement!(counter, amount \\ 1), do: bang(decrement(counter, amount))

  @doc "Returns the current value of the counter as a float."
  @spec value(t()) :: float()
  def value(%__MODULE__{ref: ref}), do: Native.counter_value(ref)

  defp unit({:ok, :ok}), do: :ok
  defp unit({:error, _} = error), do: error

  defp bang(:ok), do: :ok
  defp bang({:error, %Lorax.Error{} = error}), do: raise(error)
end
