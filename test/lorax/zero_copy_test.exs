defmodule Lorax.ZeroCopyTest do
  # Not async: the memory assertions read VM-wide counters.
  use ExUnit.Case, async: false

  alias Lorax.Doc

  @mb 1_048_576

  setup_all do
    doc = Doc.new()
    map = Doc.get_map!(doc, "m")
    text = Doc.get_text!(doc, "t")
    payload = :crypto.strong_rand_bytes(@mb + @mb)
    Lorax.Map.put!(map, "blob", {:binary, payload})
    Lorax.Text.insert!(text, 0, Base.encode64(:crypto.strong_rand_bytes(@mb)))
    Doc.commit(doc)
    {:ok, doc: doc, text: text, payload: payload}
  end

  defp settle do
    for _ <- 1..3 do
      :erlang.garbage_collect()
      Process.sleep(20)
    end
  end

  test "large snapshot export is a resource binary and round-trips", %{doc: doc, payload: payload} do
    snapshot = Doc.export!(doc)
    assert byte_size(snapshot) > @mb
    assert :binary.referenced_byte_size(snapshot) < byte_size(snapshot)

    restored = Doc.from_snapshot!(snapshot)
    assert Doc.get_deep_value(restored) == Doc.get_deep_value(doc)

    assert Lorax.Map.get(Doc.get_map!(restored, "m"), "blob") == {:binary, payload}
  end

  test "importing a sub-binary works", %{doc: doc} do
    update = Doc.export!(doc, :updates)
    padded = <<0::size(4096), update::binary, 1, 2, 3>>
    sub = binary_part(padded, 512, byte_size(update))
    assert sub == update
    assert :binary.referenced_byte_size(sub) > byte_size(sub)

    fresh = Doc.new()
    assert %{success: [_ | _]} = Doc.import!(fresh, sub)
    assert Doc.get_deep_value(fresh) == Doc.get_deep_value(doc)

    fresh = Doc.new()
    assert %{success: [_ | _]} = Doc.import_batch!(fresh, [sub])
    assert Doc.get_deep_value(fresh) == Doc.get_deep_value(doc)
  end

  test "large Text.to_string is a resource binary", %{text: text} do
    string = Lorax.Text.to_string(text)
    assert byte_size(string) > @mb
    assert :binary.referenced_byte_size(string) < byte_size(string)
    assert String.valid?(string)
  end

  test "small outputs are copied" do
    bytes = Doc.export!(Doc.new(), :updates)
    assert byte_size(bytes) < 64
    assert :binary.referenced_byte_size(bytes) == byte_size(bytes)
  end

  test "export does not duplicate the buffer on the BEAM and memory is released", %{doc: doc} do
    settle()
    baseline = :erlang.memory(:binary)

    exports = for _ <- 1..4, do: Doc.export!(doc)
    size = byte_size(hd(exports))
    assert size > @mb

    # Resource binaries are not counted as BEAM binary memory: four exports of `size` bytes
    # must not add anything near 4 * size (let alone twice that).
    grown = :erlang.memory(:binary) - baseline
    assert grown < size

    # Keep the exports alive until here, then drop them.
    assert length(exports) == 4
    settle()
    assert :erlang.memory(:binary) - baseline < size
  end
end
