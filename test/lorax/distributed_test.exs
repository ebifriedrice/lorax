defmodule Lorax.DistributedTest do
  # Needs a distributed VM and an `epmd`; run with `mix test --include distributed`.
  use ExUnit.Case, async: false

  @moduletag :distributed

  import Lorax.TestHelpers

  alias Lorax.{Document, Presence}

  setup_all do
    unless Node.alive?() do
      {:ok, _} = Node.start(:"lorax_test_#{System.unique_integer([:positive])}", :shortnames)
    end

    {:ok, peer, node} =
      :peer.start_link(%{
        name: :"lorax_peer_#{System.unique_integer([:positive])}",
        args: Enum.flat_map(:code.get_path(), &[~c"-pa", &1])
      })

    {:ok, _} = :erpc.call(node, Application, :ensure_all_started, [:lorax])

    on_exit(fn ->
      try do
        :peer.stop(peer)
      catch
        :exit, _ -> :ok
      end
    end)

    {:ok, node: node, peer: peer}
  end

  test "documents and presence converge across two nodes", %{node: node} do
    scope = unique_name("Lorax.DistScope")
    name = unique_name("Lorax.Dist")

    start_supervised!({Lorax, name: name, scope: scope})
    {:ok, _} = :erpc.call(node, Lorax.TestHelpers, :start_remote, [name, scope])

    {:ok, local} = Lorax.open(name, "shared")
    {:ok, remote} = :erpc.call(node, Lorax, :open, [name, "shared"])

    append(local, "t", "from here")
    eventually(fn -> :erpc.call(node, Document, :value, [remote]) == %{"t" => "from here"} end)

    :erpc.call(node, Document, :edit, [remote, &Lorax.TestHelpers.remote_edit/1])
    eventually(fn -> Document.value(local) == %{"t" => "from here", "r" => "from there"} end)

    {:ok, here} = Presence.open(name, "room")
    {:ok, there} = :erpc.call(node, Presence, :open, [name, "room"])
    Presence.put(here, "alice", 1)
    eventually(fn -> :erpc.call(node, Presence, :get, [there, "alice"]) == 1 end)
  end
end
