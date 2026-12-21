defmodule Lorax.Text do
  @moduledoc """
  A handle to a Loro text container.

  Obtain one from a document (for example `Lorax.Doc.get_text/2`) or from another container.
  """

  defstruct [:ref, :id]

  @type t :: %__MODULE__{ref: reference(), id: String.t()}

  defimpl Inspect do
    def inspect(%{id: id}, _opts), do: "#Lorax.Text<#{id}>"
  end
end
