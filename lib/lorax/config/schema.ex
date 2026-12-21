defmodule Lorax.Config.Schema do
  @moduledoc false

  # The NimbleOptions schemas behind `Lorax.Config`. Kept in their own module because the
  # documentation of `Lorax.Config` is generated from them at compile time.

  @bytes {:or, [:non_neg_integer, nil]}

  @memory_budget [
    max_doc_bytes: [
      type: @bytes,
      default: nil,
      doc:
        "Ceiling for the estimated memory of one document. Loro reclaims memory, and spills if it can, to stay below it, and rejects imports that cannot fit with `:memory_limit_exceeded`. Local edits are never rejected; ask `Lorax.Doc.reclaim_to_budget/1` for a verdict."
    ],
    high_watermark_bytes: [
      type: @bytes,
      default: nil,
      doc:
        "Soft limit above which Loro starts freeing caches and demoting cold container states (to the spill directory, if there is one). Defaults to about 85% of `:max_doc_bytes`."
    ],
    target_watermark_bytes: [
      type: @bytes,
      default: nil,
      doc:
        "How low demotion tries to bring memory once it has started. Defaults to about 70% of `:max_doc_bytes`."
    ],
    max_import_blob_bytes: [
      type: @bytes,
      default: nil,
      doc:
        "Largest single blob `Lorax.Doc.import/3` accepts; larger ones fail with `:memory_limit_exceeded` before anything is decoded."
    ],
    max_pending_bytes: [
      type: @bytes,
      default: nil,
      doc: "Quota for updates parked while they wait for missing dependencies."
    ],
    max_kv_block_cache_bytes: [
      type: @bytes,
      default: nil,
      doc: "Cap for the cache of decompressed storage blocks."
    ],
    max_decoded_value_cache_bytes: [
      type: @bytes,
      default: nil,
      doc: "Cap for the cache of decoded container values."
    ],
    max_undo_bytes: [
      type: @bytes,
      default: nil,
      doc: "Cap for the memory retained by undo stacks."
    ],
    spill_dir: [
      type: {:or, [:string, nil]},
      default: nil,
      doc:
        "Directory that receives spill files (`loro-kv-<os pid>-<n>.sst`). It is created if missing. `nil` keeps everything in memory."
    ]
  ]

  @doc_keys [
    record_timestamp: [
      type: {:or, [:boolean, nil]},
      default: nil,
      doc: "Whether commits record the wall-clock time. `nil` keeps Loro's default (`false`)."
    ],
    change_merge_interval: [
      type: {:or, [:integer, nil]},
      default: nil,
      doc:
        "Seconds within which consecutive local commits of one peer merge into one change. `nil` keeps Loro's default."
    ]
  ]

  @undo_keys [
    max_undo_steps: [
      type: {:or, [:non_neg_integer, nil]},
      default: nil,
      doc: "Depth of the undo stack. `nil` keeps Loro's default (100)."
    ],
    merge_interval: [
      type: {:or, [:integer, nil]},
      default: nil,
      doc:
        "Milliseconds within which consecutive commits merge into one undo step. `nil` keeps Loro's default (0)."
    ]
  ]

  @spill_keys [
    clean_orphans_on_start: [
      type: :boolean,
      default: true,
      doc:
        "Delete spill files left behind by OS processes that no longer exist from the configured `:spill_dir` when the application starts."
    ],
    check_errors: [
      type: {:in, [:after_write, false]},
      default: :after_write,
      doc:
        "When to look for spill write failures. `:after_write` checks after `commit`, the `import` family and `set_memory_budget` on documents that spill; `false` never checks (use `Lorax.Doc.take_spill_error/1` yourself)."
    ],
    log_errors: [
      type: :boolean,
      default: true,
      doc: "Whether a detected spill failure is also logged with `Logger.warning/1`."
    ]
  ]

  @top_level [
    memory_budget: [
      type: {:or, [nil, {:keyword_list, @memory_budget}]},
      default: nil,
      doc:
        "Budget applied to every document created by `Lorax.Doc.new/1`, `Lorax.Doc.from_snapshot/2`, `Lorax.Doc.fork/2` and `Lorax.Doc.fork_at/3`. `nil` means unbounded, with no spilling. The keys are listed below."
    ],
    doc: [
      type: :keyword_list,
      keys: @doc_keys,
      default: [],
      doc:
        "Defaults applied to documents created by `Lorax.Doc.new/1` and `Lorax.Doc.from_snapshot/2`."
    ],
    undo: [
      type: :keyword_list,
      keys: @undo_keys,
      default: [],
      doc: "Defaults applied by `Lorax.UndoManager.new/2`."
    ],
    ephemeral_timeout: [
      type: :non_neg_integer,
      default: 30_000,
      doc:
        "Milliseconds after which `Lorax.EphemeralStore.new/0` stores drop entries that were not updated."
    ],
    spill: [
      type: :keyword_list,
      keys: @spill_keys,
      default: [],
      doc: "How Lorax treats spill files and spill failures."
    ],
    copy_threshold: [
      type: :non_neg_integer,
      default: 64,
      doc:
        "Outputs shorter than this many bytes are copied into the BEAM heap; longer ones are handed over as resource binaries that reference native memory. Applied when the `:lorax` application starts."
    ]
  ]

  @doc false
  def top_level, do: @top_level

  @doc false
  def memory_budget, do: @memory_budget

  @doc false
  # The default of a top-level key.
  def default(key) do
    case Keyword.fetch!(@top_level, key) do
      spec ->
        case Keyword.fetch!(spec, :type) do
          :keyword_list ->
            spec
            |> Keyword.fetch!(:keys)
            |> Enum.map(fn {k, s} -> {k, Keyword.fetch!(s, :default)} end)

          _ ->
            Keyword.fetch!(spec, :default)
        end
    end
  end
end
