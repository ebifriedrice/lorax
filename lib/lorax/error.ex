defmodule Lorax.Error do
  @moduledoc """
  Exception returned (as `{:error, %Lorax.Error{}}`) or raised (by `!` functions) when a Loro
  operation fails.

  `:kind` is one of `:decode`, `:not_found`, `:out_of_bound`, `:invalid_argument`, `:tree`,
  `:container_deleted`, `:detached`, `:import`, `:peer_conflict`, `:transaction`, `:undo`,
  `:encode` or `:unknown`.
  """

  defexception [:kind, :message]

  @type t :: %__MODULE__{kind: atom(), message: String.t()}
end
