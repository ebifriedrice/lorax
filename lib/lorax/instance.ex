defmodule Lorax.Instance do
  @moduledoc false

  # Names and shared state of one Lorax instance. The instance name is an atom; everything
  # else is derived from it, so any process of the node can find the parts without a lookup.

  def registry(name), do: Module.concat(name, "Registry")
  def document_supervisor(name), do: Module.concat(name, "DocumentSupervisor")
  def presence_registry(name), do: Module.concat(name, "PresenceRegistry")
  def presence_supervisor(name), do: Module.concat(name, "PresenceSupervisor")
  def default_scope(name), do: Module.concat(name, "Scope")

  @doc """
  The configuration the instance published at startup: `%{storage: {module, state},
  storage_opts: ..., scope: atom, document: keyword, presence: keyword}`.

  Raises `ArgumentError` if the instance is not running.
  """
  def fetch!(name) do
    case Registry.meta(registry(name), :instance) do
      {:ok, info} -> info
      :error -> raise ArgumentError, "Lorax instance #{inspect(name)} is not started"
    end
  rescue
    ArgumentError -> raise ArgumentError, "Lorax instance #{inspect(name)} is not started"
  end

  @doc false
  # Starts the `:pg` scope, or does nothing when it is already running.
  def start_scope(scope, true) do
    case :pg.start_link(scope) do
      {:ok, pid} -> {:ok, pid}
      {:error, {:already_started, _pid}} -> :ignore
      other -> other
    end
  end

  def start_scope(_scope, false), do: :ignore

  defmodule Boot do
    @moduledoc false

    # Initializes the storage once its process is up and publishes the instance information
    # in the registry, where document processes read it. Restarted together with everything
    # started after the storage when the storage restarts.

    use GenServer

    def start_link(config), do: GenServer.start_link(__MODULE__, config)

    @impl true
    def init(config) do
      {module, storage_opts} = config.storage
      storage_opts = Keyword.put(storage_opts, :instance, config.name)

      case module.init(storage_opts) do
        {:ok, state} ->
          info = %{
            name: config.name,
            storage: {module, state},
            scope: config.scope,
            document: config.document,
            presence: config.presence
          }

          :ok = Registry.put_meta(Lorax.Instance.registry(config.name), :instance, info)
          {:ok, nil}

        {:error, reason} ->
          {:stop, {:storage_init_failed, reason}}
      end
    end
  end
end
