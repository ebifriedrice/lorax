defmodule Lorax.DoctestTest do
  use ExUnit.Case, async: true

  doctest Lorax
  doctest Lorax.Doc
  doctest Lorax.Error
  doctest Lorax.Events
  doctest Lorax.VersionVector
  doctest Lorax.Frontiers
  doctest Lorax.Counter
  doctest Lorax.Map
  doctest Lorax.Text
  doctest Lorax.UndoManager
  doctest Lorax.EphemeralStore
  doctest Lorax.Config
  doctest Lorax.Spill
end
