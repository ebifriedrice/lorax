defmodule Lorax.Storage.MemoryTest do
  use Lorax.StorageCase, adapter: Lorax.Storage.Memory, options: fn _dir -> [] end
end
