defmodule Lorax.Storage.FileTest do
  use Lorax.StorageCase,
    adapter: Lorax.Storage.File,
    options: fn dir -> [dir: dir] end,
    durable: true

  alias Lorax.Storage.File, as: Store

  test "a torn tail is truncated and later appends survive", %{state: s, dir: dir} do
    for n <- 1..3, do: {:ok, ^n} = Store.append_update(s, "d", "update-#{n}", durability: :sync)
    log = Path.join(dir, "_" <> Base.url_encode64("d", padding: false) <> ".log")
    full = File.read!(log)

    for cut <- [1, 7, 15, 23] do
      File.write!(log, binary_part(full, 0, byte_size(full) - cut))
      assert {:ok, %{updates: ["update-1", "update-2"]}} = Store.load(s, "d")
      assert File.stat!(log).size < byte_size(full)
      File.write!(log, full)
    end
  end

  test "a corrupt frame ends the log there", %{state: s, dir: dir} do
    for n <- 1..3, do: Store.append_update(s, "d", "update-#{n}", [])
    log = Path.join(dir, "_" <> Base.url_encode64("d", padding: false) <> ".log")
    data = File.read!(log)
    frame = div(byte_size(data), 3)

    flipped =
      binary_part(data, 0, frame + 20) <>
        <<255>> <> binary_part(data, frame + 21, byte_size(data) - frame - 21)

    File.write!(log, flipped)

    assert {:ok, %{updates: ["update-1"]}} = Store.load(s, "d")
    assert File.stat!(log).size == frame
  end

  test "a damaged snapshot is an error, not an empty document", %{state: s, dir: dir} do
    :ok = Store.compact(s, "d", "snapshot-bytes", :all, [])
    snap = Path.join(dir, "_" <> Base.url_encode64("d", padding: false) <> ".snap")
    File.write!(snap, "garbage")
    assert {:error, :corrupt_snapshot} = Store.load(s, "d")
  end
end
