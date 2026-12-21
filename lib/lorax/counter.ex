defmodule Lorax.Counter do
  @moduledoc """
  A handle to a Loro counter container.

  Obtain one from a document (for example `Lorax.Doc.get_counter/2`) or from another container.
  """

  defstruct [:ref, :id]

  @type t :: %__MODULE__{ref: reference(), id: String.t()}

  defimpl Inspect do
    def inspect(%{id: id}, _opts), do: "#Lorax.Counter<#{id}>"
  end
end
