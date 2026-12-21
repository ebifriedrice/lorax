defmodule Lorax.MixProject do
  use Mix.Project

  @version "0.1.0"
  @source_url "https://github.com/ebifriedrice/lorax"

  def project do
    [
      app: :lorax,
      version: @version,
      elixir: "~> 1.17",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      name: "Lorax",
      description: "Elixir bindings for the Loro CRDT library, built on Rustler.",
      source_url: @source_url,
      package: package(),
      docs: docs()
    ]
  end

  def application do
    [extra_applications: [:logger]]
  end

  defp deps do
    [
      {:rustler, "~> 0.38.0"},
      {:rustler_precompiled, "~> 0.10.1"},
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
        "guides/getting_started.md",
        "guides/sync.md",
        "guides/events.md",
        "guides/zero_copy.md",
        "CHANGELOG.md"
      ],
      groups_for_extras: [Guides: ~r{guides/}],
      groups_for_modules: [
        Document: [Lorax, Lorax.Doc],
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
