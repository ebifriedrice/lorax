defmodule Lorax.CursorTest do
  use ExUnit.Case, async: true

  alias Lorax.{Cursor, Doc}

  # Positional behaviour (cursors surviving concurrent inserts) needs a text or list API that
  # produces cursors; it is covered once those containers are merged.

  test "garbage bytes are rejected" do
    assert {:error, %Lorax.Error{kind: :decode}} = Cursor.decode(<<1, 2, 3>>)
    assert {:error, %Lorax.Error{kind: :decode}} = Cursor.from_bytes(<<>>)
    assert_raise Lorax.Error, fn -> Cursor.from_bytes!(<<1>>) end
  end

  test "cursor_pos rejects garbage cursors" do
    doc = Doc.new()
    assert {:error, %Lorax.Error{}} = Doc.cursor_pos(doc, %Cursor{bytes: <<1, 2, 3>>})
  end
end
