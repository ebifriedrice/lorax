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
  """
end
