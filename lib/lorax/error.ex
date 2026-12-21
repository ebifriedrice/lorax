defmodule Lorax.Error do
  @moduledoc """
  The exception returned as `{:error, %Lorax.Error{}}`, and raised by `!` functions, when a
  Loro operation fails.

  Fields:

    * `:kind` - a `t:kind/0` atom naming the class of failure.
    * `:message` - a human-readable description from Loro or from Lorax.

  ## Kinds

  | Kind                 | Meaning                                                              |
  | -------------------- | -------------------------------------------------------------------- |
  | `:decode`            | Binary data (update, snapshot, cursor, version vector) is invalid.    |
  | `:not_found`         | A container, tree node, change or version does not exist.             |
  | `:out_of_bound`      | An index, position or range lies outside the container.               |
  | `:invalid_argument`  | An argument has the wrong shape, such as an unsupported value type or a dead pid. |
  | `:tree`              | A tree operation is invalid, for example a move that creates a cycle. |
  | `:container_deleted` | The container has been deleted.                                       |
  | `:detached`          | The document is detached and does not accept edits.                   |
  | `:import`            | An import cannot be applied, for example while a transaction is open or when the updates depend on history a shallow document no longer has. |
  | `:peer_conflict`     | Operation ids clash, for example because a peer id is used concurrently. |
  | `:transaction`       | A transaction could not be started or finished.                       |
  | `:undo`              | An undo or redo operation failed.                                     |
  | `:encode`            | Data could not be encoded.                                            |
  | `:memory_limit_exceeded` | A memory budget (`:max_doc_bytes`, `:max_import_blob_bytes`, `:max_pending_bytes`) would be exceeded. See `Lorax.Config`. |
  | `:timeout`           | `Lorax.Text.update/2` or `Lorax.Text.update_by_line/2` gave up diffing. |
  | `:unknown`           | Any other failure.                                                    |

  ## Examples

      iex> {:error, %Lorax.Error{kind: kind}} = Lorax.Doc.from_snapshot("not a snapshot")
      iex> kind
      :decode
  """

  defexception [:kind, :message]

  @typedoc "The class of a failure; see the table in the module documentation."
  @type kind ::
          :decode
          | :not_found
          | :out_of_bound
          | :invalid_argument
          | :tree
          | :container_deleted
          | :detached
          | :import
          | :peer_conflict
          | :transaction
          | :undo
          | :encode
          | :memory_limit_exceeded
          | :timeout
          | :unknown

  @type t :: %__MODULE__{kind: kind(), message: String.t()}
end
