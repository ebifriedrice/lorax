defmodule Lorax do
  @moduledoc """
  Elixir bindings for [Loro](https://loro.dev), a CRDT library, built on Rustler.

  This module is the entry point of the API. A document is a `Lorax.Doc`; its content is a set
  of named root containers: `Lorax.Map`, `Lorax.List`, `Lorax.MovableList`, `Lorax.Text`,
  `Lorax.Tree` and `Lorax.Counter`. Change notifications are described in `Lorax.Events`,
  undo in `Lorax.UndoManager` and transient presence state in `Lorax.EphemeralStore`.

  ## Conventions

    * Functions that can fail return `{:ok, value}`, or `:ok` when there is no value, and
      `{:error, %Lorax.Error{}}` otherwise. Most have a `!` variant that returns the value or
      raises `Lorax.Error`.
    * Handles (`Lorax.Doc`, the container structs, `Lorax.UndoManager`,
      `Lorax.EphemeralStore`) are references to native resources. They can be shared between
      processes of one node.
    * Operations are staged until `Lorax.Doc.commit/2`.

  The library tracks loro 1.21.2. For a guided introduction see
  [Your first collaborative document](first_collaborative_document.md).
  """

  @doc """
  Creates an empty document. See `Lorax.Doc.new/1` for the options.

      iex> doc = Lorax.new_doc(peer_id: 7)
      iex> Lorax.Doc.peer_id(doc)
      7
  """
  @spec new_doc(keyword()) :: Lorax.Doc.t()
  defdelegate new_doc(opts \\ []), to: Lorax.Doc, as: :new
end
