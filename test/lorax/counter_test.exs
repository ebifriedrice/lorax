defmodule Lorax.CounterTest do
  use ExUnit.Case, async: true

  alias Lorax.{Counter, Doc}

  test "increment and decrement accept integers and floats" do
    doc = Doc.new()
    counter = Doc.get_counter!(doc, "c")
    assert Counter.value(counter) == 0.0
    assert :ok = Counter.increment(counter, 5)
    assert :ok = Counter.decrement(counter, 1.5)
    assert :ok = Counter.increment(counter)
    assert Counter.value(counter) == 4.5
    assert :ok = Counter.decrement!(counter)
    assert Counter.value(counter) == 3.5
  end

  test "concurrent increments from two docs are summed" do
    a = Doc.new(peer_id: 1)
    b = Doc.new(peer_id: 2)
    ca = Doc.get_counter!(a, "c")
    cb = Doc.get_counter!(b, "c")
    Counter.increment!(ca, 3)
    Counter.increment!(cb, 4)
    Doc.commit(a)
    Doc.commit(b)

    Doc.import!(b, Doc.export!(a, :snapshot))
    Doc.import!(a, Doc.export!(b, :snapshot))

    assert Counter.value(ca) == 7.0
    assert Counter.value(cb) == 7.0
  end

  test "inspect shows the container id" do
    counter = Doc.get_counter!(Doc.new(), "c")
    assert inspect(counter) == "#Lorax.Counter<cid:root-c:Counter>"
  end
end
