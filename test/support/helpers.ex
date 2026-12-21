defmodule Lorax.TestHelpers do
  @moduledoc false

  import ExUnit.Assertions

  def unique_name(prefix \\ "Lorax.Test"), do: :"#{prefix}#{System.unique_integer([:positive])}"

  def tmp_dir do
    dir = Path.join(System.tmp_dir!(), "lorax-test-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    ExUnit.Callbacks.on_exit(fn -> File.rm_rf!(dir) end)
    dir
  end

  @doc "Polls `fun` until it returns a truthy value, for at most `timeout` milliseconds."
  def eventually(fun, timeout \\ 3_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_eventually(fun, deadline)
  end

  defp do_eventually(fun, deadline) do
    case fun.() do
      falsy when falsy in [nil, false] ->
        if System.monotonic_time(:millisecond) > deadline do
          flunk("condition not met in time")
        else
          Process.sleep(5)
          do_eventually(fun, deadline)
        end

      value ->
        value
    end
  end

  @doc "Appends `text` to the text container `name` through `Lorax.Document.edit/3`."
  def append(doc, name, text) do
    Lorax.Document.edit(doc, fn d ->
      {:ok, t} = Lorax.Doc.get_text(d, name)
      Lorax.Text.insert(t, Lorax.Text.length(t), text)
    end)
  end

  def text(doc, name), do: Lorax.Document.value(doc)[name]

  @doc "Starts an instance that outlives the calling process, for `:erpc` from the tests."
  def start_remote(name, scope) do
    {:ok, pid} = Lorax.start_link(name: name, scope: scope)
    Process.unlink(pid)
    {:ok, pid}
  end

  @doc "An edit function that can be shipped to another node."
  def remote_edit(doc) do
    {:ok, t} = Lorax.Doc.get_text(doc, "r")
    Lorax.Text.insert(t, 0, "from there")
  end
end
