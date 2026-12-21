# How to build and ship precompiled NIFs

By default Lorax compiles its Rust library when you build the project, which requires a Rust
toolchain. Precompiled libraries, downloaded with
[RustlerPrecompiled](https://hex.pm/packages/rustler_precompiled), avoid that. This guide
covers using them as an application developer and publishing them as the maintainer.

## Use precompiled libraries in your application

Set the environment variable before compiling Lorax:

```bash
LORAX_PRECOMPILED=1 mix deps.compile lorax
```

or enable it in configuration, which is read at compile time:

```elixir
# config/config.exs
import Config

config :lorax, :precompiled, true
```

The matching library for your platform and NIF version is downloaded from the GitHub release
of the same version and checked against the checksums shipped in the package.

> #### Force a local build {: .tip}
>
> `LORAX_BUILD=1` compiles from source even when precompiled mode is on. Use it when your
> platform has no published library or when you work on the native code.

## Publish a release

The workflow in `.github/workflows/release.yml` builds the library for every supported
target and NIF version, and attaches the archives to the GitHub release, whenever a tag
starting with `v` is pushed.

1. Update `@version` in `mix.exs` and the changelog, and commit.
2. Tag the commit and push the tag:

   ```bash
   git tag v0.1.0
   git push origin v0.1.0
   ```

3. Wait for the workflow to finish building every target and uploading the archives to the
   release.
4. Generate the checksum file from the published archives:

   ```bash
   mix rustler_precompiled.download Lorax.Native --all --print
   ```

   This writes `checksum-Elixir.Lorax.Native.exs` at the project root.
5. Commit the checksum file, then publish the package with `mix hex.publish`. The `package`
   configuration includes `checksum-*.exs`, so the file reaches your users.

The tag version and `@version` must agree, because the download URL contains the version.

## Add a target

Targets and NIF versions are listed twice and must stay in step: in the `targets` and
`nif_versions` options of `use RustlerPrecompiled` in `lib/lorax/native.ex`, and in the matrix
of `.github/workflows/release.yml`. Add the target to both, and release again.
