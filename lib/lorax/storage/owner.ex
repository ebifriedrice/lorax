defmodule Lorax.Storage.Owner do
  @moduledoc false

  # A process that exists to own something for a storage adapter: an ETS table, a database
  # handle. It runs the adapter's `:setup` function on start, passes the result to
  # `:publish`, and runs `:cleanup` with it when it terminates.

  use GenServer

  def child_spec(opts) do
    %{
      id: Keyword.fetch!(opts, :id),
      start: {GenServer, :start_link, [__MODULE__, opts]},
      type: :worker,
      shutdown: 30_000
    }
  end

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)

    case opts[:setup].() do
      {:ok, owned} ->
        if publish = opts[:publish], do: publish.(owned)
        {:ok, %{owned: owned, cleanup: opts[:cleanup]}}

      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl true
  def terminate(_reason, %{owned: owned, cleanup: cleanup}) do
    if cleanup, do: cleanup.(owned)
    :ok
  end
end
