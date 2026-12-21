defmodule Lorax.Native do
  @moduledoc false

  # Low-level NIF bindings. Use the public modules (`Lorax.Doc`, `Lorax.Map`, ...) instead.
  #
  # Each area keeps its NIF stubs in `Lorax.Native.<Area>`, a module whose `__using__/1`
  # injects the stubs into this module, so that every stub is defined in `Lorax.Native`
  # (where the NIF library is loaded) while the source stays split per area.

  if System.get_env("LORAX_PRECOMPILED") == "1" or
       Application.compile_env(:lorax, :precompiled, false) do
    @version Mix.Project.config()[:version]
    @source_url "https://github.com/ebifriedrice/lorax"

    use RustlerPrecompiled,
      otp_app: :lorax,
      crate: "lorax_nif",
      base_url: "#{@source_url}/releases/download/v#{@version}",
      version: @version,
      nif_versions: ["2.15", "2.16", "2.17"],
      targets: ~w(
        x86_64-unknown-linux-gnu
        x86_64-unknown-linux-musl
        aarch64-unknown-linux-gnu
        aarch64-unknown-linux-musl
        x86_64-apple-darwin
        aarch64-apple-darwin
        x86_64-pc-windows-msvc
        x86_64-pc-windows-gnu
      ),
      force_build: System.get_env("LORAX_BUILD") in ["1", "true"]
  else
    @mode if Mix.env() == :prod, do: :release, else: :debug

    use Rustler, otp_app: :lorax, crate: "lorax_nif", mode: @mode
  end

  use Lorax.Native.Doc
  use Lorax.Native.Memory
  use Lorax.Native.Map
  use Lorax.Native.List
  use Lorax.Native.MovableList
  use Lorax.Native.Text
  use Lorax.Native.Counter
  use Lorax.Native.Tree
  use Lorax.Native.Events
  use Lorax.Native.Undo
  use Lorax.Native.Ephemeral
  use Lorax.Native.Version
  use Lorax.Native.Cursor
end
