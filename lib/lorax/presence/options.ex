defmodule Lorax.Presence.Options do
  @moduledoc false

  @schema [
    timeout: [
      type: {:or, [:non_neg_integer, nil]},
      doc:
        "Milliseconds after which an entry that was not refreshed expires. Defaults to the `:timeout` of the `:presence` configuration, then to `:ephemeral_timeout` (30 seconds)."
    ],
    sweep_interval: [
      type: {:or, [:non_neg_integer, {:in, [:infinity]}]},
      doc:
        "Milliseconds between the sweeps that remove expired entries. Default 5 seconds; `:infinity` disables them (use `Lorax.Presence.sweep/1`)."
    ],
    cluster: [
      type: :boolean,
      default: true,
      doc: "Whether to sync with the servers of the same topic through `:pg`. Default `true`."
    ]
  ]

  def schema, do: @schema

  def resolve!(instance_info, call_opts) do
    call_opts = NimbleOptions.validate!(call_opts, @schema)
    layered = Keyword.merge(Lorax.Config.get(:presence), instance_info.presence)

    timeout =
      call_opts[:timeout] || layered[:timeout] || Lorax.Config.get(:ephemeral_timeout)

    [
      timeout: timeout,
      sweep_interval: call_opts[:sweep_interval] || layered[:sweep_interval],
      cluster: call_opts[:cluster]
    ]
  end
end
