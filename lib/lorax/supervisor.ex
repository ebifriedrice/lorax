defmodule Lorax.Supervisor do
  @schema [
    name: [type: :atom, required: true, doc: "The name of the instance, an atom. Required."],
    storage: [
      type: {:tuple, [:atom, :keyword_list]},
      doc:
        "The storage, `{module, options}`. Defaults to `{Lorax.Storage.Memory, []}`; see `Lorax.Storage`."
    ],
    scope: [
      type: {:or, [:atom, nil]},
      doc:
        "The `:pg` scope. Defaults to a scope named after the instance. Instances sharing a scope sync their documents and presence."
    ],
    start_scope: [
      type: :boolean,
      doc: "Whether to start the scope. Defaults to `true`; an already running scope is reused."
    ],
    document: [
      type: :keyword_list,
      default: [],
      doc: "Defaults for the documents of the instance. See `Lorax.Document`."
    ],
    presence: [
      type: :keyword_list,
      default: [],
      doc: "Defaults for the presence servers of the instance. See `Lorax.Presence`."
    ]
  ]

  @moduledoc """
  The supervisor of one Lorax instance, the process tree behind `Lorax.open/3`.

  Add it to your supervision tree as `{Lorax, options}`; `Lorax.child_spec/1` builds a child
  specification for this module. See
  [How to run Lorax in your supervision tree](run_lorax_in_your_supervision_tree.md).

  ## What it starts

    * a `Registry` that maps document ids to `Lorax.Document` processes;
    * a second `Registry` for `Lorax.Presence` processes;
    * the `:pg` scope the documents and presence servers use to find their peers, unless it
      is already running;
    * the process of the storage, if its adapter has one (`c:Lorax.Storage.child_spec/1`);
    * a `DynamicSupervisor` for documents and one for presence servers.

  The children are started with the `:rest_for_one` strategy in that order, so a crash of the
  storage restarts the documents, which reload from it, and a crash of a document does not
  touch the others. All process names derive from the instance name: for `MyApp.Lorax` they
  are `MyApp.Lorax.Registry`, `MyApp.Lorax.DocumentSupervisor` and so on.

  ## Options

  Everything but `:name` defaults to the `:instance` section of `Lorax.Config`.

  #{NimbleOptions.docs(@schema)}

  `:document` and `:presence` take the options of `Lorax.open/3` and `Lorax.Presence.open/3`
  that you want to be the defaults of this instance. They sit between the application
  configuration and the options of the call.
  """

  use Supervisor

  @document_keys [
    :idle_timeout,
    :compact_every,
    :durability,
    :sync_interval,
    :cluster,
    :hibernate_after
  ]

  @doc "Starts the supervisor of an instance. See the module documentation for the options."
  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts) do
    config = config!(opts)
    Supervisor.start_link(__MODULE__, config, name: config.name)
  end

  @doc false
  def config!(opts) do
    opts = NimbleOptions.validate!(opts, @schema)
    defaults = Lorax.Config.get(:instance)
    name = opts[:name]
    document = validate_defaults!(opts[:document], :document)
    presence = validate_defaults!(opts[:presence], :presence)

    %{
      name: name,
      storage: Keyword.get(opts, :storage, defaults[:storage]),
      scope: Keyword.get(opts, :scope) || defaults[:scope] || Lorax.Instance.default_scope(name),
      start_scope: Keyword.get(opts, :start_scope, defaults[:start_scope]),
      document: document,
      presence: presence
    }
  end

  defp validate_defaults!(opts, :document) do
    Keyword.validate!(
      opts,
      @document_keys ++ [:memory_budget, :record_timestamp, :change_merge_interval, :undo]
    )
  end

  defp validate_defaults!(opts, :presence),
    do: Keyword.validate!(opts, [:sweep_interval, :timeout])

  @impl true
  def init(config) do
    {module, storage_opts} = config.storage
    storage_opts = Keyword.put(storage_opts, :instance, config.name)
    Code.ensure_loaded(module)

    storage_children =
      if function_exported?(module, :child_spec, 1),
        do: [module.child_spec(storage_opts)],
        else: []

    children =
      [
        {Registry, keys: :unique, name: Lorax.Instance.registry(config.name)},
        {Registry, keys: :unique, name: Lorax.Instance.presence_registry(config.name)},
        %{
          id: :scope,
          start: {Lorax.Instance, :start_scope, [config.scope, config.start_scope]},
          type: :supervisor
        }
      ] ++
        storage_children ++
        [
          %{id: :boot, start: {Lorax.Instance.Boot, :start_link, [config]}},
          {DynamicSupervisor,
           strategy: :one_for_one, name: Lorax.Instance.document_supervisor(config.name)},
          {DynamicSupervisor,
           strategy: :one_for_one, name: Lorax.Instance.presence_supervisor(config.name)}
        ]

    Supervisor.init(children, strategy: :rest_for_one)
  end
end
