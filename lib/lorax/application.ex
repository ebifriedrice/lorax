defmodule Lorax.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    config = Lorax.Config.validate!()

    :ok = Lorax.Native.set_copy_threshold(config[:copy_threshold])
    clean_orphans(config)

    Supervisor.start_link([], strategy: :one_for_one, name: Lorax.ApplicationSupervisor)
  end

  defp clean_orphans(config) do
    with true <- config[:spill][:clean_orphans_on_start],
         budget when is_list(budget) <- config[:memory_budget],
         dir when is_binary(dir) <- budget[:spill_dir] do
      case Lorax.Spill.clean_orphans(dir) do
        {:ok, []} ->
          :ok

        {:ok, deleted} ->
          require Logger
          Logger.info("Lorax removed #{length(deleted)} orphaned spill file(s) from #{dir}")

        {:error, reason} ->
          require Logger
          Logger.warning("Lorax could not clean spill directory #{dir}: #{inspect(reason)}")
      end
    end

    :ok
  end
end
