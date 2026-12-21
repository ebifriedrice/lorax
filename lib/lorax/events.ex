defmodule Lorax.Subscription do
  @moduledoc """
  A live subscription returned by `Lorax.Events`.

  `:id` is the integer that tags every message sent for this subscription. The subscription
  stays active until `Lorax.Events.unsubscribe/1` is called or the process that receives
  the messages exits, whichever comes first. Discarding the struct has no effect, so
  `{:ok, _} = Lorax.Events.subscribe(doc)` is safe. `Lorax.Events.alive?/1` tells whether a
  subscription is still active.
  """

  defstruct [:ref, :id]

  @type t :: %__MODULE__{ref: reference(), id: pos_integer()}

  defimpl Inspect do
    def inspect(%{id: id}, _opts), do: "#Lorax.Subscription<#{id}>"
  end
end

defmodule Lorax.Events do
  @moduledoc """
  Subscriptions to document changes.

  Loro emits events when a transaction is committed, so edits are only reported after
  `Lorax.Doc.commit/2` (or an import or checkout). Callbacks never run user code inside
  the NIF; events are queued and a dedicated native thread sends them to the subscriber
  process as messages:

    * `{:lorax_event, id, %Lorax.Event{}}` for `subscribe/2`
    * `{:lorax_local_update, id, binary}` for `subscribe_local_update/2`, where `binary` is an
      update that can be fed to `Lorax.Doc.import/3` on another replica
    * `{:lorax_jsonpath, id}` for `subscribe_jsonpath/3`
    * `{:lorax_ephemeral, id, %{by: ..., added: [k], updated: [k], removed: [k]}}` and
      `{:lorax_ephemeral_update, id, binary}` for `Lorax.EphemeralStore.subscribe/2` and
      `Lorax.EphemeralStore.subscribe_local_update/2`

  `id` is the `:id` of the returned `Lorax.Subscription`.

  ## Lifetime

  Like `Phoenix.PubSub`, a subscription is tied to its receiving process, the `pid` given at
  subscription time (the caller by default), not to the returned struct. It stays active until
  `unsubscribe/1` or until that process exits; the native side monitors the process and
  detaches the subscription when it goes down. Subscribing on behalf of another pid ties the
  lifetime to that pid. Subscribing a pid that is already dead returns
  `{:error, %Lorax.Error{kind: :invalid_argument}}`.

  Delivery is asynchronous, and
  messages of one subscription arrive in commit order.

  ## Example

      {:ok, sub} = Lorax.Events.subscribe(doc)
      :ok = Lorax.Map.put(map, "k", "v")
      :ok = Lorax.Doc.commit(doc)

      receive do
        {:lorax_event, id, %Lorax.Event{by: :local}} when id == sub.id -> :ok
      end
  """

  alias Lorax.{Native, Subscription}

  @type target :: Lorax.Doc.t() | struct()

  @doc """
  Subscribes `pid` (default: the caller) to changes of a document or a single container.
  The subscription lasts until `unsubscribe/1` or until `pid` exits.

  Passing a `Lorax.Doc` reports every change; passing a container struct reports changes
  to that container and its descendants.
  """
  @spec subscribe(target(), pid()) :: {:ok, Subscription.t()} | {:error, Lorax.Error.t()}
  def subscribe(target, pid \\ self())

  def subscribe(%Lorax.Doc{ref: ref}, pid) when is_pid(pid) do
    wrap(Native.events_subscribe_root(ref, pid))
  end

  def subscribe(%{__struct__: _, ref: ref, id: id}, pid) when is_binary(id) and is_pid(pid) do
    wrap(Native.events_subscribe_handle(ref, pid))
  end

  @doc """
  Subscribes to a single container of `doc`.

  The container is given as a container struct or a container id string.
  """
  @spec subscribe(Lorax.Doc.t(), struct() | String.t(), pid()) ::
          {:ok, Subscription.t()} | {:error, Lorax.Error.t()}
  def subscribe(%Lorax.Doc{ref: ref}, container, pid) when is_pid(pid) do
    wrap(Native.events_subscribe_container(ref, container_id(container), pid))
  end

  @doc "Like `subscribe/2` but raises on error."
  @spec subscribe!(target(), pid()) :: Subscription.t()
  def subscribe!(target, pid \\ self()), do: bang(subscribe(target, pid))

  @doc """
  Subscribes `pid` to the update binaries produced by local commits of `doc`.

  Useful to stream changes to other replicas or to persist them.
  """
  @spec subscribe_local_update(Lorax.Doc.t(), pid()) ::
          {:ok, Subscription.t()} | {:error, Lorax.Error.t()}
  def subscribe_local_update(%Lorax.Doc{ref: ref}, pid \\ self()) when is_pid(pid) do
    wrap(Native.events_subscribe_local_update(ref, pid))
  end

  @doc "Like `subscribe_local_update/2` but raises on error."
  @spec subscribe_local_update!(Lorax.Doc.t(), pid()) :: Subscription.t()
  def subscribe_local_update!(doc, pid \\ self()), do: bang(subscribe_local_update(doc, pid))

  @doc """
  Subscribes `pid` to a JSONPath query over `doc`.

  The subscriber receives `{:lorax_jsonpath, id}` whenever a change might affect the query
  result. The message carries no payload: it is a hint to re-run `Lorax.Doc.jsonpath/2`, and
  it may fire when the result turns out unchanged.
  """
  @spec subscribe_jsonpath(Lorax.Doc.t(), String.t(), pid()) ::
          {:ok, Subscription.t()} | {:error, Lorax.Error.t()}
  def subscribe_jsonpath(%Lorax.Doc{ref: ref}, path, pid \\ self())
      when is_binary(path) and is_pid(pid) do
    wrap(Native.events_subscribe_jsonpath(ref, path, pid))
  end

  @doc """
  Cancels a subscription. Messages already queued may still arrive.

  Calling it again for the same subscription, or after the receiver has exited, is a no-op.
  """
  @spec unsubscribe(Subscription.t()) :: :ok
  def unsubscribe(%Subscription{ref: ref}) do
    {:ok, :ok} = Native.events_unsubscribe(ref)
    :ok
  end

  @doc """
  Returns whether the subscription is still active, that is, neither unsubscribed nor
  released because its receiving process exited.
  """
  @spec alive?(Subscription.t()) :: boolean()
  def alive?(%Subscription{ref: ref}), do: Native.events_alive(ref)

  defp container_id(id) when is_binary(id), do: id
  defp container_id(%{id: id}) when is_binary(id), do: id

  defp wrap({:ok, {ref, id}}), do: {:ok, %Subscription{ref: ref, id: id}}
  defp wrap({:error, _} = error), do: error

  defp bang({:ok, value}), do: value
  defp bang({:error, error}), do: raise(error)
end
