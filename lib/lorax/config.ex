defmodule Lorax.Config do
  @moduledoc """
  Application-wide defaults for Lorax, read from the `:lorax` application environment.

  Everything here has a default, so Lorax works without any configuration. Set only what you
  want to change, in `config/runtime.exs` so that the values can come from environment
  variables in a release:

      # config/runtime.exs
      import Config

      config :lorax,
        memory_budget: [
          max_doc_bytes: 256 * 1024 * 1024,
          spill_dir: System.get_env("LORAX_SPILL_DIR", "/var/lib/myapp/lorax-spill")
        ],
        doc: [record_timestamp: true],
        ephemeral_timeout: 10_000

  The configuration is validated when the `:lorax` application starts, so a typo or a value of
  the wrong type stops the boot with a message that names the offending key. Values read later
  are not validated again: change the environment at runtime with care, and call `validate!/0`
  afterwards to check it. Options passed to a function always win over the configured default;
  see [How to configure Lorax](configure_lorax.md) for recipes.

  ## Keys

  #{NimbleOptions.docs(Lorax.Config.Schema.top_level())}

  ### The `:memory_budget` options

  #{NimbleOptions.docs(Lorax.Config.Schema.memory_budget())}

  A budget with no key set bounds nothing. Setting `:spill_dir` without a watermark or
  `:max_doc_bytes` makes Loro move memory to disk at every opportunity, which is rarely wanted;
  pair it with `:max_doc_bytes`. The meaning of each limit is explained in
  [How to bound memory and spill to disk](bound_memory_and_spill_to_disk.md).

  ### The OTP layer

  `:instance`, `:document` and `:presence` are the defaults of the processes started by
  `{Lorax, name: ...}`, `Lorax.open/3` and `Lorax.Presence.open/3`. They apply to every
  instance of the node; an instance can override them with its own `:document` and
  `:presence` options, and a call to `open` overrides both:

      config :lorax,
        instance: [storage: {Lorax.Storage.RocksDB, path: "/var/lib/myapp/lorax"}],
        document: [idle_timeout: :timer.minutes(30), durability: :sync],
        presence: [sweep_interval: 2_000]

  See [How to run Lorax in your supervision tree](run_lorax_in_your_supervision_tree.md).
  Note that a storage path set here is the same for every instance of the node; instances that
  need their own directory pass `:storage` to `{Lorax, ...}` instead.

  ## Compile-time configuration

  `:precompiled` is read at compile time (`Application.compile_env/3`) and cannot be changed
  at runtime. Set it in `config/config.exs` of the project that depends on Lorax to download a
  prebuilt library instead of compiling the Rust crate; see
  [How to ship precompiled NIFs](ship_precompiled_nifs.md).

  | Key            | Type      | Default | Meaning                                              |
  | -------------- | --------- | ------- | ---------------------------------------------------- |
  | `:precompiled` | `boolean` | `false` | Use RustlerPrecompiled instead of building from source. |

  ## Precedence

  From strongest to weakest: an option passed to the function, the option given to the
  instance (for the OTP layer), the value in the application environment, Loro's own default. For `:memory_budget`, a per-call keyword is merged over the
  configured one key by key, and `memory_budget: nil` removes the configured budget for that
  call. A `nil` for a single key, as in `memory_budget: [spill_dir: nil]`, drops that key.
  """

  alias Lorax.Config.Schema

  @typedoc "A memory budget: the limits that are set, as a keyword list. See the module documentation."
  @type memory_budget :: [
          max_doc_bytes: non_neg_integer(),
          high_watermark_bytes: non_neg_integer(),
          target_watermark_bytes: non_neg_integer(),
          max_import_blob_bytes: non_neg_integer(),
          max_pending_bytes: non_neg_integer(),
          max_kv_block_cache_bytes: non_neg_integer(),
          max_decoded_value_cache_bytes: non_neg_integer(),
          max_undo_bytes: non_neg_integer(),
          spill_dir: String.t()
        ]

  @doc """
  Validates the whole `:lorax` application environment and returns it with defaults filled in.

  Raises `ArgumentError` naming the offending key if a value is invalid. Unknown keys are
  rejected too, with the exception of `:precompiled`.

      iex> Lorax.Config.validate!()[:copy_threshold]
      64
  """
  @spec validate!() :: keyword()
  def validate! do
    env = Application.get_all_env(:lorax) |> Keyword.drop([:precompiled, :included_applications])

    case NimbleOptions.validate(env, Schema.top_level()) do
      {:ok, config} -> config
      {:error, error} -> raise ArgumentError, "invalid :lorax configuration: " <> error.message
    end
  end

  @doc """
  Returns the configured value of `key`, or its default.

  The value is read without validation (the application validated it at start), but nested
  keywords such as `:spill` are completed with their defaults.

      iex> Lorax.Config.get(:ephemeral_timeout)
      30000
      iex> Lorax.Config.get(:spill)[:log_errors]
      true
  """
  @spec get(atom()) :: term()
  def get(key)
      when key in [
             :memory_budget,
             :doc,
             :undo,
             :spill,
             :ephemeral_timeout,
             :copy_threshold,
             :instance,
             :document,
             :presence
           ] do
    defaults = Schema.default(key)

    case {Application.get_env(:lorax, key, defaults), defaults} do
      {value, defaults} when is_list(value) and is_list(defaults) ->
        Keyword.merge(defaults, value)

      {value, _} ->
        value
    end
  end

  @doc false
  # Resolves the budget for a document: the configured budget merged under the per-call
  # `:memory_budget` option, validated and stripped of unset keys.
  @spec resolve_budget(keyword()) :: memory_budget()
  def resolve_budget(opts) do
    base = get(:memory_budget) || []

    merged =
      case Keyword.fetch(opts, :memory_budget) do
        :error ->
          base

        {:ok, nil} ->
          []

        {:ok, given} when is_list(given) ->
          Keyword.merge(base, given)

        {:ok, other} ->
          raise ArgumentError,
                "expected :memory_budget to be a keyword list or nil, got: #{inspect(other)}"
      end

    validate_budget!(merged)
  end

  @doc false
  # Validates a budget given by the caller as is, without merging the configured one.
  @spec validate_budget!(keyword()) :: memory_budget()
  def validate_budget!(budget) do
    case NimbleOptions.validate(budget, Schema.memory_budget()) do
      {:ok, budget} -> Enum.reject(budget, fn {_key, value} -> is_nil(value) end)
      {:error, error} -> raise ArgumentError, "invalid :memory_budget: " <> error.message
    end
  end

  @doc false
  # The value of a per-document or per-manager setting: the option if given, else the
  # configured default under `section`, else `nil` (meaning Loro's own default).
  @spec setting(keyword(), :doc | :undo | :instance | :document | :presence, atom()) :: term()
  def setting(opts, section, key) do
    case Keyword.fetch(opts, key) do
      {:ok, value} -> value
      :error -> get(section)[key]
    end
  end

  @doc false
  @spec spill_option(:clean_orphans_on_start | :check_errors | :log_errors) :: term()
  def spill_option(key) do
    case Keyword.fetch(Application.get_env(:lorax, :spill, []), key) do
      {:ok, value} -> value
      :error -> Keyword.fetch!(Schema.default(:spill), key)
    end
  end
end
