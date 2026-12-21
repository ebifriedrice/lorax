defmodule Lorax do
  @moduledoc """
  Elixir bindings for [Loro](https://loro.dev), a CRDT library, built on Rustler.

  This module is the entry point of the API. A document is a `Lorax.Doc`; its content is a set
  of named root containers: `Lorax.Map`, `Lorax.List`, `Lorax.MovableList`, `Lorax.Text`,
  `Lorax.Tree` and `Lorax.Counter`. Change notifications are described in `Lorax.Events`,
  undo in `Lorax.UndoManager` and transient presence state in `Lorax.EphemeralStore`.

  ## Conventions

    * Functions that can fail return `{:ok, value}`, or `:ok` when there is no value, and
      `{:error, %Lorax.Error{}}` otherwise. Most have a `!` variant that returns the value or
      raises `Lorax.Error`.
    * Handles (`Lorax.Doc`, the container structs, `Lorax.UndoManager`,
      `Lorax.EphemeralStore`) are references to native resources. They can be shared between
      processes of one node.
    * Operations are staged until `Lorax.Doc.commit/2`.

  ## Running documents

  Besides the low-level handles, Lorax has an OTP layer that runs documents as supervised,
  persisted, clustered processes. Add `{Lorax, name: MyApp.Lorax}` to your supervision tree, and
  then:

      {:ok, doc} = Lorax.open(MyApp.Lorax, "notes/1")

      Lorax.Document.edit(doc, fn d ->
        {:ok, text} = Lorax.Doc.get_text(d, "body")
        Lorax.Text.insert(text, 0, "Hello")
      end)

      Lorax.Document.value(doc)
      #=> %{"body" => "Hello"}

  It works with no configuration, keeping documents in memory; pass `storage:` to persist them.
  The functions of this module find, start and stop documents; `Lorax.Document` edits and reads
  them, `Lorax.Presence` shares who is online, `Lorax.Storage` is the persistence behaviour and
  `Lorax.Supervisor` documents the instance options.

  The library tracks loro 1.21.2. For a guided introduction see
  [Your first collaborative document](first_collaborative_document.md).
  """

  @doc """
  Returns a child specification that starts a Lorax instance, for use in a supervision tree.

      children = [
        {Lorax, name: MyApp.Lorax, storage: {Lorax.Storage.RocksDB, path: "/var/lib/myapp/lorax"}}
      ]

  See `Lorax.Supervisor` for the options. All of them but `:name` have defaults.
  """
  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) do
    %{
      id: Keyword.get(opts, :name, __MODULE__),
      start: {Lorax.Supervisor, :start_link, [opts]},
      type: :supervisor
    }
  end

  @doc "Starts an instance outside of a supervision tree, for scripts and tests. See `child_spec/1`."
  @spec start_link(keyword()) :: Supervisor.on_start()
  defdelegate start_link(opts), to: Lorax.Supervisor

  @typedoc "The name of a Lorax instance."
  @type instance :: atom()

  @typedoc "The id of a document: any binary."
  @type doc_id :: binary()

  @doc """
  Finds the document `doc_id` of `instance`, starting it if it is not running, and returns its
  pid.

  Starting loads the document from the storage of the instance, so a document that was edited
  before comes back as it was. Several processes may open the same id at the same time; they
  all get the same pid. The options are those of `Lorax.Document`, and apply only if this call
  starts the document: options for a document that is already open are ignored.

      {:ok, doc} = Lorax.open(MyApp.Lorax, "invoice/42", idle_timeout: :timer.minutes(1))

  Returns `{:error, reason}` if the document cannot be loaded, for example because the storage
  failed or holds corrupt data. Raises `ArgumentError` if `instance` is not running or an
  option is invalid.
  """
  @spec open(instance(), doc_id(), keyword()) :: {:ok, pid()} | {:error, term()}
  def open(instance, doc_id, opts \\ []) when is_atom(instance) and is_binary(doc_id) do
    info = Lorax.Instance.fetch!(instance)

    case whereis(instance, doc_id) do
      nil -> start_document(instance, info, doc_id, opts)
      pid -> {:ok, pid}
    end
  end

  defp start_document(instance, info, doc_id, opts) do
    spec = %{
      id: doc_id,
      start:
        {Lorax.Document, :start_link,
         [{instance, doc_id, Lorax.Document.Options.resolve!(info, opts)}]},
      restart: :transient,
      shutdown: 30_000
    }

    case DynamicSupervisor.start_child(Lorax.Instance.document_supervisor(instance), spec) do
      {:ok, pid} -> await_load(pid)
      {:error, {:already_started, pid}} -> {:ok, pid}
      {:error, _} = error -> error
    end
  end

  defp await_load(pid) do
    case Lorax.Document.ready(pid) do
      :ok -> {:ok, pid}
      {:error, reason} -> {:error, reason}
    end
  catch
    :exit, reason -> {:error, reason}
  end

  @doc """
  Stops the document gracefully: it writes a snapshot, drops the updates it covers and exits.

  Returns `:ok`, also when the document is not open. Subscribers receive no message; they can
  watch the pid. The document is loaded again by the next `open/3`.
  """
  @spec close(instance(), doc_id()) :: :ok
  def close(instance, doc_id) when is_atom(instance) and is_binary(doc_id) do
    case whereis(instance, doc_id) do
      nil ->
        :ok

      pid ->
        GenServer.stop(pid, :normal, :infinity)
        :ok
    end
  catch
    :exit, {:noproc, _} -> :ok
  end

  @doc """
  Returns the pid of the open document `doc_id`, or `nil`.

      Lorax.whereis(MyApp.Lorax, "nobody-opened-this")
      #=> nil
  """
  @spec whereis(instance(), doc_id()) :: pid() | nil
  def whereis(instance, doc_id) when is_atom(instance) and is_binary(doc_id) do
    case Registry.lookup(Lorax.Instance.registry(instance), doc_id) do
      [{pid, _}] -> if Process.alive?(pid), do: pid
      [] -> nil
    end
  end

  @doc """
  Closes the document and removes it, with its snapshot and updates, from the storage.

  Other copies of the document in the cluster are not touched, and will share their state
  with a copy that is opened again.
  """
  @spec delete(instance(), doc_id()) :: :ok | {:error, term()}
  def delete(instance, doc_id) when is_atom(instance) and is_binary(doc_id) do
    # The document must not write a snapshot back while it is being deleted.
    case whereis(instance, doc_id) do
      nil -> :ok
      pid -> Lorax.Document.discard(pid)
    end

    {mod, state} = Lorax.Instance.fetch!(instance).storage
    mod.delete(state, doc_id)
  end

  @doc """
  Lists the ids of the documents in the storage of the instance, open or not.
  """
  @spec list(instance()) :: {:ok, [doc_id()]} | {:error, term()}
  def list(instance) when is_atom(instance) do
    {mod, state} = Lorax.Instance.fetch!(instance).storage
    mod.list(state)
  end

  @doc """
  Creates an empty document. See `Lorax.Doc.new/1` for the options.

      iex> doc = Lorax.new_doc(peer_id: 7)
      iex> Lorax.Doc.peer_id(doc)
      7
  """
  @spec new_doc(keyword()) :: Lorax.Doc.t()
  defdelegate new_doc(opts \\ []), to: Lorax.Doc, as: :new
end
