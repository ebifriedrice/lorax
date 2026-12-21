defmodule Lorax.Subscription do
  @moduledoc """
  A handle to a subscription created through `Lorax.Events`.

  Fields:

    * `:id` - the positive integer that tags every message of the subscription.
    * `:ref` - the native subscription resource.

  The handle is used with `Lorax.Events.unsubscribe/1` and `Lorax.Events.alive?/1`. The
  subscription is bound to the receiving process, not to the handle: it lasts until it is
  unsubscribed or the process exits, and discarding the handle does not cancel it.
  """

  defstruct [:ref, :id]

  @typedoc "A subscription handle."
  @type t :: %__MODULE__{ref: reference(), id: pos_integer()}

  defimpl Inspect do
    def inspect(%{id: id}, _opts), do: "#Lorax.Subscription<#{id}>"
  end
end

defmodule Lorax.Events do
  @moduledoc """
  Subscriptions to document, container, update and presence changes, delivered as messages.

  Subscribing associates a receiving process with a source. The receiving process is the `pid`
  argument, the caller by default. Messages are tagged with the `:id` of the returned
  `Lorax.Subscription`. For the reasoning behind the design see
  [Event delivery and subscription lifetime](event_delivery_and_lifetime.md); for recipes see
  [How to react to changes](react_to_changes.md).

  ## Messages

  | Message                                                    | Sent for                                                                                  |
  | ---------------------------------------------------------- | ----------------------------------------------------------------------------------------- |
  | `{:lorax_event, id, %Lorax.Event{}}`                       | `subscribe/2`, `subscribe/3`                                                              |
  | `{:lorax_local_update, id, binary}`                        | `subscribe_local_update/2`; `binary` is accepted by `Lorax.Doc.import/3`                  |
  | `{:lorax_jsonpath, id}`                                    | `subscribe_jsonpath/3`; carries no payload                                                |
  | `{:lorax_ephemeral, id, %{by: by, added: keys, updated: keys, removed: keys}}` | `Lorax.EphemeralStore.subscribe/2`; `by` is `:local`, `:import` or `:timeout` |
  | `{:lorax_ephemeral_update, id, binary}`                    | `Lorax.EphemeralStore.subscribe_local_update/2`; `binary` is accepted by `Lorax.EphemeralStore.apply/2` |

  Binaries of 64 bytes or more are resource binaries backed by native memory.

  ## Delivery guarantees

    * Events are produced when a transaction commits, when updates are imported and when the
      document is checked out. Uncommitted edits are not reported.
    * Delivery is asynchronous: a dispatcher thread sends the messages shortly after the
      triggering call returns. No user code runs inside the NIF.
    * Messages of one document are sent in the order of the commits, imports and checkouts
      that produced them.
    * A subscription lasts until `unsubscribe/1` or until the receiving process exits.
      Discarding the returned struct has no effect. See `alive?/1`.
    * Subscribing a dead process returns `{:error, %Lorax.Error{kind: :invalid_argument}}`.
    * Messages queued before an unsubscription may still arrive after it.

  ## Examples

      iex> doc = Lorax.new_doc()
      iex> {:ok, map} = Lorax.Doc.get_map(doc, "m")
      iex> {:ok, sub} = Lorax.Events.subscribe(doc)
      iex> :ok = Lorax.Map.put(map, "k", "v")
      iex> :ok = Lorax.Doc.commit(doc)
      iex> receive do
      ...>   {:lorax_event, id, %Lorax.Event{by: by}} when id == sub.id -> by
      ...> after
      ...>   1000 -> :timeout
      ...> end
      :local
  """

  alias Lorax.{Native, Subscription}

  @typedoc "A document or a container struct accepted by `subscribe/2`."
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

      iex> doc = Lorax.new_doc()
      iex> {:ok, sub} = Lorax.Events.subscribe(doc)
      iex> Lorax.Events.alive?(sub)
      true
      iex> :ok = Lorax.Events.unsubscribe(sub)
      iex> Lorax.Events.alive?(sub)
      false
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
