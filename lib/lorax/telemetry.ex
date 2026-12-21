defmodule Lorax.Telemetry do
  @moduledoc """
  The `:telemetry` events Lorax emits.

  Attach a handler with `:telemetry.attach/4`:

      :telemetry.attach(
        "lorax-spill-errors",
        [:lorax, :spill, :error],
        fn _event, _measurements, %{message: message}, _config ->
          MyApp.Alerts.warn("Lorax spill failure: " <> message)
        end,
        nil
      )

  ## `[:lorax, :spill, :error]`

  A document with a `:spill_dir` failed to write a spill file, for example because the disk is
  full or the directory is no longer writable. The data is not lost: it stays in memory, so the
  document keeps growing instead of moving to disk.

    * Measurements: `%{}`.
    * Metadata: `%{doc: Lorax.Doc.t(), message: String.t()}`, the document and Loro's
      description of the failure.

  Lorax looks for such failures after `Lorax.Doc.commit/2`, the `import` family and
  `Lorax.Doc.set_memory_budget/2`, and only for documents that spill. Each failure is reported
  once. Set `spill: [check_errors: false]` in `Lorax.Config` to disable the check, and
  `spill: [log_errors: false]` to keep the event but drop the `Logger` warning that goes with it.

  ## Documents

  The processes of `Lorax.Document` emit spans through `:telemetry.span/3`. Each span has a
  `:start` event, a `:stop` event with a `:duration` measurement in native time units, and an
  `:exception` event if the callback raises. The metadata of all of them has `:instance`
  (the instance name) and `:doc_id`.

  | Event prefix                           | Wraps                                                          | Extra `:stop` metadata |
  | -------------------------------------- | -------------------------------------------------------------- | ---------------------- |
  | `[:lorax, :document, :load]`           | Reading the storage and rebuilding the document at start.      | `:result`, `:ok` or `:error` |
  | `[:lorax, :document, :edit]`           | One `Lorax.Document.edit/3`: the function, commit and append.  |                        |
  | `[:lorax, :document, :compact]`        | Writing a snapshot and dropping the updates it covers.         | `:result`, `:ok` or `:error` |
  | `[:lorax, :document, :apply_update]`   | One `Lorax.Document.apply_update/3`: import and append.        |                        |

  ## `[:lorax, :storage, :append]`

  An update was appended to the storage, by a local edit, an `apply_update` or a sync message.

    * Measurements: `%{bytes: non_neg_integer()}`, the size of the update.
    * Metadata: `%{instance: atom(), doc_id: binary(), seq: pos_integer()}`, the sequence
      number the storage assigned.

  ## `[:lorax, :sync, :update_received]`

  A document received an update from another copy of itself through `:pg`, before importing it.

    * Measurements: `%{bytes: non_neg_integer()}`.
    * Metadata: `%{instance: atom(), doc_id: binary()}`.
  """
end
