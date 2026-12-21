defmodule Lorax.MixProject do
  use Mix.Project

  @version "0.1.0"
  @source_url "https://github.com/lorax-crdt/lorax"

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
      docs: [main: "Lorax", source_ref: "v#{@version}"]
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

  defp package do
    [
      licenses: ["MIT"],
      links: %{"GitHub" => @source_url},
      files: ~w(lib native/lorax_nif/src native/lorax_nif/Cargo.toml native/lorax_nif/Cargo.lock
                checksum-*.exs mix.exs README.md)
    ]
  end
end
