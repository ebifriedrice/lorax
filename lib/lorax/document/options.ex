defmodule Lorax.Document.Options do
  @moduledoc false

  # The options of `Lorax.open/3`: the schema, and the resolution of the three layers of
  # defaults (call, instance, application configuration).

  @schema [
    peer_id: [
      type: {:or, [:non_neg_integer, nil]},
      default: nil,
      doc:
        "The Loro peer id of this copy, an unsigned 64-bit integer. By default a random one is chosen every time the document starts. Fix it only if exactly one process in the cluster edits the document under that id: two peers with one id corrupt the history."
    ],
    undo: [
      type: {:or, [:boolean, :keyword_list, nil]},
      default: nil,
      doc:
        "`true`, or the options of `Lorax.UndoManager.new/2`, to enable `Lorax.Document.undo/1` and `redo/1`."
    ],
    memory_budget: [
      type: {:or, [:keyword_list, nil]},
      doc: "A `:memory_budget` as in `Lorax.Doc.new/1`. Defaults to the configured budget."
    ],
    record_timestamp: [
      type: {:or, [:boolean, nil]},
      doc: "As in `Lorax.Doc.new/1`."
    ],
    change_merge_interval: [
      type: {:or, [:integer, nil]},
      doc: "As in `Lorax.Doc.new/1`."
    ],
    idle_timeout: [
      type: {:or, [:non_neg_integer, {:in, [:infinity]}]},
      doc:
        "Milliseconds without a call after which a document with no subscribers compacts and stops. Default `:timer.minutes(10)`; `:infinity` disables it."
    ],
    compact_every: [
      type: :pos_integer,
      doc: "Updates appended between two compactions. Default `500`."
    ],
    durability: [
      type: {:in, [:buffered, :sync]},
      doc: "`:buffered` (default) or `:sync`, passed to the storage with every write."
    ],
    sync_interval: [
      type: {:or, [:non_neg_integer, {:in, [:infinity]}]},
      doc:
        "Milliseconds between anti-entropy rounds with the other copies. Default `:timer.seconds(30)`; `:infinity` disables them."
    ],
    cluster: [
      type: :boolean,
      doc: "Whether to sync with other copies of the document through `:pg`. Default `true`."
    ],
    hibernate_after: [
      type: {:or, [:non_neg_integer, {:in, [:infinity]}]},
      doc: "Milliseconds of inactivity before the process hibernates. Default 15 seconds."
    ]
  ]

  def schema, do: @schema

  @doc false
  # Returns the validated options of one document as a keyword list with every key set.
  def resolve!(instance_info, call_opts) do
    call_opts = NimbleOptions.validate!(call_opts, @schema)
    layered = Keyword.merge(Lorax.Config.get(:document), instance_info.document)

    for {key, _} <- @schema do
      value =
        case Keyword.get(call_opts, key) do
          nil -> Keyword.get(layered, key)
          v -> v
        end

      {key, value}
    end
  end
end
