defmodule Lorax.Storage.RocksDBTest do
  use Lorax.StorageCase,
    adapter: Lorax.Storage.RocksDB,
    options: fn dir -> [path: Path.join(dir, "db")] end,
    durable: true

  test "ids too long for the key layout are rejected", %{state: s} do
    long = String.duplicate("x", 70_000)
    assert {:error, :invalid_doc_id} = Lorax.Storage.RocksDB.append_update(s, long, "u", [])
  end
end
