defmodule Lorax do
  @moduledoc """
  Elixir bindings for [Loro](https://loro.dev), a high-performance CRDT library, built on
  Rustler.

  A `Lorax.Doc` holds a tree of containers (`Lorax.Map`, `Lorax.List`, `Lorax.MovableList`,
  `Lorax.Text`, `Lorax.Tree`, `Lorax.Counter`). Two replicas converge by exchanging the
  binaries produced by `Lorax.Doc.export/2`:

      a = Lorax.new_doc()
      b = Lorax.new_doc()

      {:ok, map} = Lorax.Doc.get_map(a, "root")
      :ok = Lorax.Map.put(map, "greeting", "hello")
      Lorax.Doc.commit(a)

      b |> Lorax.Doc.import!(Lorax.Doc.export!(a, {:updates, Lorax.Doc.oplog_vv(b)}))

  Large exported binaries are backed directly by Rust memory and released by the garbage
  collector; imports read the given binary in place.
  """

  @doc "Creates an empty document. See `Lorax.Doc.new/1`."
  @spec new_doc(keyword()) :: Lorax.Doc.t()
  defdelegate new_doc(opts \\ []), to: Lorax.Doc, as: :new
end
