defmodule Lorax.DoctestTest do
  use ExUnit.Case, async: true

  doctest Lorax
  doctest Lorax.Doc
  doctest Lorax.Error
  doctest Lorax.Events
end
