defmodule Lorax.Cursor do
  @moduledoc """
  A stable position inside a list, movable list or text container, held in Loro's
  binary cursor encoding so it can be stored or sent between peers as-is.
  """

  @enforce_keys [:bytes]
  defstruct [:bytes]

  @type t :: %__MODULE__{bytes: binary()}
end
