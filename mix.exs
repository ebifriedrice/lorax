defmodule Lorax.MixProject do
  use Mix.Project

  @version "0.1.0"
  @source_url "https://github.com/ebifriedrice/lorax"

  # erlang-rocksdb compiles RocksDB from source unless told to fetch the release-built NIF,
  # which takes tens of minutes. Default to the prebuilt one; set the variable to 0 to build.
  System.get_env("ERLANG_ROCKSDB_PREBUILT") || System.put_env("ERLANG_ROCKSDB_PREBUILT", "1")

  def project do
    [
      app: :lorax,
      version: @version,
      elixir: "~> 1.17",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      elixirc_paths: elixirc_paths(Mix.env()),
      name: "Lorax",
      description: "Elixir bindings for the Loro CRDT library, built on Rustler.",
      source_url: @source_url,
      package: package(),
      docs: docs()
    ]
  end

  def application do
    [extra_applications: [:logger], mod: {Lorax.Application, []}]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:rustler, "~> 0.38.0"},
      {:rustler_precompiled, "~> 0.10.1"},
      {:nimble_options, "~> 1.1"},
      {:telemetry, "~> 1.2"},
      {:rocksdb, git: "https://github.com/Enma-Studios/erlang-rocksdb.git", tag: "v3.2.0"},
      {:ex_doc, "~> 0.40", only: :dev, runtime: false},
      {:benchee, "~> 1.5", only: :dev, runtime: false},
      {:stream_data, "~> 1.4", only: :test}
    ]
  end

  defp docs do
    [
      main: "readme",
      source_ref: "v#{@version}",
      extras: [
        "README.md",
        "guides/tutorials/first_collaborative_document.md",
        "guides/tutorials/shared_document_across_processes.md",
        "guides/howto/sync_two_peers.md",
        "guides/howto/persist_and_restore.md",
        "guides/howto/react_to_changes.md",
        "guides/howto/edit_rich_text.md",
        "guides/howto/undo_and_redo.md",
        "guides/howto/bound_memory_and_spill_to_disk.md",
        "guides/howto/configure_lorax.md",
        "guides/howto/share_presence.md",
        "guides/howto/travel_in_time.md",
        "guides/howto/keep_positions_stable.md",
        "guides/howto/work_with_trees.md",
        "guides/howto/ship_precompiled_nifs.md",
        "guides/howto/run_lorax_in_your_supervision_tree.md",
        "guides/howto/persist_documents_with_rocksdb.md",
        "guides/howto/write_a_storage_adapter.md",
        "guides/howto/sync_documents_across_a_cluster.md",
        "guides/howto/build_presence_with_lorax_presence.md",
        "guides/howto/use_lorax_with_phoenix_channels.md",
        "guides/explanation/crdts_and_the_loro_model.md",
        "guides/explanation/values_between_loro_and_elixir.md",
        "guides/explanation/zero_copy_across_the_nif_boundary.md",
        "guides/explanation/event_delivery_and_lifetime.md",
        "guides/explanation/scheduling_and_concurrency.md",
        "guides/explanation/processes_storage_and_sync.md",
        "CHANGELOG.md"
      ],
      groups_for_extras: [
        Tutorials: ~r{guides/tutorials/},
        "How-to guides": ~r{guides/howto/},
        Explanation: ~r{guides/explanation/}
      ],
      groups_for_modules: [
        Document: [Lorax, Lorax.Doc],
        "Processes & Storage": [
          Lorax.Supervisor,
          Lorax.Document,
          Lorax.Presence,
          Lorax.Storage,
          Lorax.Storage.Memory,
          Lorax.Storage.File,
          Lorax.Storage.RocksDB
        ],
        Containers: [
          Lorax.Map,
          Lorax.List,
          Lorax.MovableList,
          Lorax.Text,
          Lorax.Tree,
          Lorax.Counter
        ],
        "Sync & Versions": [Lorax.VersionVector, Lorax.Frontiers, Lorax.Cursor],
        Collaboration: [
          Lorax.Events,
          Lorax.Event,
          Lorax.Subscription,
          Lorax.UndoManager,
          Lorax.EphemeralStore
        ],
        Configuration: [Lorax.Config, Lorax.Spill, Lorax.Telemetry],
        Errors: [Lorax.Error]
      ]
    ]
  end

  defp package do
    [
      licenses: ["MIT"],
      links: %{"GitHub" => @source_url},
      files: ~w(lib native/lorax_nif/src native/lorax_nif/Cargo.toml native/lorax_nif/Cargo.lock
                checksum-*.exs mix.exs README.md CHANGELOG.md LICENSE guides)
    ]
  end
end
