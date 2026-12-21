defmodule Lorax.Storage do
  @moduledoc """
  The behaviour of persistence backends for `Lorax.Document`.

  A storage keeps, for every document id, one snapshot and an ordered log of updates. A
  `Lorax.Document` appends every committed or imported update to the log as it happens and,
  from time to time, replaces the log by a fresh snapshot (compaction). Loading a document
  imports the snapshot and then the updates. Loro imports are idempotent and commutative, so a
  storage is free to return a snapshot together with updates that the snapshot already
  covers; this is what makes compaction safe against crashes.

  Three adapters are shipped: `Lorax.Storage.Memory` (the default, lost when the node stops),
  `Lorax.Storage.File` and `Lorax.Storage.RocksDB`. The how-to guide
  [How to write a storage adapter](write_a_storage_adapter.md) walks through a custom one.

  ## Instance state

  `init/1` runs once per Lorax instance and returns a state term that is handed to every other
  callback. The state is shared by all the document processes of the instance, so every
  callback must be safe to call concurrently from many processes. Adapters that need a
  long-lived process (to own an ETS table or a database handle) implement the optional
  `child_spec/1`; the instance supervisor starts it before it calls `init/1`. Both callbacks
  receive the options of the `storage: {module, options}` tuple with the instance name added
  as `:instance`.

  ## Sequence numbers

  Every appended update gets a sequence number, a positive integer that grows by one for each
  update of a document, starting at 1 (`append_update/4` returns it). A compaction names the
  highest sequence number its snapshot covers, and removes the updates up to and including that
  number, never more. An update appended while a compaction is running has a higher number than
  the covered one, so it is kept. This is the whole concurrency contract of `compact/5`.

  ## Durability

  The `opts` of `append_update/4` and `compact/5` carry `durability: :buffered | :sync`.
  `:sync` asks the adapter to flush to stable storage before returning (an `fsync` for the
  file adapter, a synchronous write for RocksDB); adapters without durable media ignore it.
  """

  @typedoc "A document id."
  @type doc_id :: binary()

  @typedoc "The state returned by `c:init/1`."
  @type state :: term()

  @typedoc "The position of an update in the log of its document, starting at 1."
  @type seq :: pos_integer()

  @typedoc "The result of loading a document. `:last_seq` is `0` for a document with no updates."
  @type loaded :: %{
          snapshot: binary() | nil,
          updates: [binary()],
          last_seq: non_neg_integer()
        }

  @typedoc "Write options: `durability: :buffered | :sync`."
  @type write_opts :: [durability: :buffered | :sync]

  @doc """
  Prepares the storage and returns the state shared by all documents of the instance.

  Called after the process of `c:child_spec/1`, if any, has started.
  """
  @callback init(opts :: keyword()) :: {:ok, state()} | {:error, term()}

  @doc """
  The child specification of a process the storage needs, for example the owner of an ETS
  table or a database handle. Optional.
  """
  @callback child_spec(opts :: keyword()) :: Supervisor.child_spec()

  @doc """
  Returns the snapshot and the updates of a document.

  `:updates` is ordered by sequence number and `:last_seq` is the highest one assigned so far
  (including the numbers of updates a compaction removed). A document that does not exist loads
  as `%{snapshot: nil, updates: [], last_seq: 0}`.
  """
  @callback load(state(), doc_id()) :: {:ok, loaded()} | {:error, term()}

  @doc "Appends an update to the log of a document and returns its sequence number."
  @callback append_update(state(), doc_id(), update :: binary(), write_opts()) ::
              {:ok, seq()} | {:error, term()}

  @doc """
  Atomically replaces the log by a snapshot.

  `covered` is the highest sequence number the snapshot includes, or `:all` for every update
  appended up to the moment of the call. The snapshot is stored and the updates with a sequence
  number up to `covered` are removed as one step: a reader sees either the old state or the new
  one. Updates with higher numbers survive.
  """
  @callback compact(
              state(),
              doc_id(),
              snapshot :: binary(),
              covered :: non_neg_integer() | :all,
              write_opts()
            ) :: :ok | {:error, term()}

  @doc "Removes a document, its snapshot and its updates. Deleting an absent document succeeds."
  @callback delete(state(), doc_id()) :: :ok | {:error, term()}

  @doc "Lists the ids of all stored documents, in no particular order."
  @callback list(state()) :: {:ok, [doc_id()]} | {:error, term()}

  @optional_callbacks child_spec: 1
end
