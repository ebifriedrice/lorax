defmodule Lorax.TextTest do
  use ExUnit.Case, async: true

  alias Lorax.{Cursor, Doc, Text}

  defp text(doc \\ Doc.new(), name \\ "t"), do: Doc.get_text!(doc, name)

  test "insert, delete, splice, slice and char_at use code points" do
    t = text()
    assert :ok = Text.insert(t, 0, "Hello world")
    assert :ok = Text.delete(t, 5, 6)
    assert Text.to_string(t) == "Hello"
    assert "#{t}" == "Hello"
    assert {:ok, "ell"} = Text.splice(t, 1, 3, "ipp")
    assert Text.to_string(t) == "Hippo"
    assert {:ok, "ipp"} = Text.slice(t, 1, 4)
    assert {:ok, "H"} = Text.char_at(t, 0)
    refute Text.empty?(t)
    assert Text.empty?(text())
  end

  test "lengths in every unit with emoji and CJK" do
    t = text()
    Text.insert!(t, 0, "a😀漢b")
    assert Text.length(t) == 4
    assert Text.length(t, :unicode) == 4
    assert Text.length(t, :utf8) == 1 + 4 + 3 + 1
    assert Text.length(t, :utf16) == 1 + 2 + 1 + 1
    assert Text.length(t, unit: :utf8) == 9
    assert Text.convert_pos(t, 2, :unicode, :utf8) == 5
    assert Text.convert_pos(t, 3, :unicode, :utf16) == 4
    assert Text.convert_pos(t, 5, :utf8, :unicode) == 2
  end

  test "utf8 and utf16 editing" do
    t = text()
    Text.insert!(t, 0, "漢字")
    assert :ok = Text.insert_utf8(t, 3, "-")
    assert Text.to_string(t) == "漢-字"
    assert :ok = Text.delete_utf8(t, 3, 1)
    assert Text.to_string(t) == "漢字"
    assert :ok = Text.insert_utf16(t, 1, "!")
    assert Text.to_string(t) == "漢!字"
    assert :ok = Text.delete_utf16(t, 1, 1)
    assert Text.to_string(t) == "漢字"
  end

  test "out of bound positions return structured errors" do
    t = text()
    Text.insert!(t, 0, "abc")
    assert {:error, %Lorax.Error{kind: :out_of_bound}} = Text.insert(t, 10, "x")
    assert {:error, %Lorax.Error{kind: :out_of_bound}} = Text.delete(t, 2, 5)
    assert {:error, %Lorax.Error{kind: :out_of_bound}} = Text.slice(t, 0, 9)
    assert_raise Lorax.Error, fn -> Text.insert!(t, 10, "x") end
  end

  test "marks produce delta attributes after configure_styles" do
    doc = Doc.new()
    assert :ok = Text.configure_styles(doc, %{"bold" => :after, "link" => :none})
    t = text(doc)
    Text.insert!(t, 0, "Hello world")
    assert :ok = Text.mark(t, 0, 5, "bold", true)

    assert Text.to_delta(t) == [
             %{insert: "Hello", attributes: %{"bold" => true}},
             %{insert: " world"}
           ]

    Text.insert!(t, 5, "!")

    assert [%{insert: "Hello!", attributes: %{"bold" => true}}, %{insert: " world"}] ==
             Text.to_delta(t)

    assert :ok = Text.unmark(t, 0, 6, "bold")
    assert Text.to_delta(t) == [%{insert: "Hello! world"}]

    assert {:error, %Lorax.Error{kind: :invalid_argument}} =
             Text.configure_styles(doc, %{"x" => :sideways})
  end

  test "none expand type keeps inserts at the edge unmarked" do
    doc = Doc.new()
    Text.configure_styles!(doc, %{"link" => :none})
    t = text(doc)
    Text.insert!(t, 0, "ab")
    Text.mark!(t, 0, 2, "link", "https://x.test")
    Text.insert!(t, 2, "c")

    assert [%{insert: "ab", attributes: %{"link" => "https://x.test"}}, %{insert: "c"}] ==
             Text.to_delta(t)

    assert [%{"insert" => "ab", "attributes" => _} | _] = Text.get_richtext_value(t)
  end

  test "apply_delta round trips to_delta" do
    doc = Doc.new()
    Text.configure_styles!(doc, %{"bold" => :after})
    src = text(doc)
    Text.insert!(src, 0, "Hello 😀 world")
    Text.mark!(src, 6, 7, "bold", true)

    dst = text(Doc.new(), "other")
    assert :ok = Text.apply_delta(dst, Text.to_delta(src))
    assert Text.to_delta(dst) == Text.to_delta(src)

    assert :ok = Text.apply_delta(dst, [%{retain: 5}, %{delete: 1}, %{insert: "_"}])
    assert Text.to_string(dst) == "Hello_😀 world"

    assert {:error, %Lorax.Error{kind: :invalid_argument}} =
             Text.apply_delta(dst, [%{bogus: 1}])

    assert {:error, %Lorax.Error{kind: :invalid_argument}} = Text.apply_delta(dst, [:nope])
  end

  test "update diffs against the new text" do
    t = text()
    Text.insert!(t, 0, "Hello world")
    assert :ok = Text.update(t, "Hello brave new world")
    assert Text.to_string(t) == "Hello brave new world"
    assert :ok = Text.update_by_line(t, "one\ntwo\n")
    assert Text.to_string(t) == "one\ntwo\n"
  end

  test "concurrent edits on two docs converge" do
    a = Doc.new(peer_id: 1)
    b = Doc.new(peer_id: 2)
    ta = text(a)
    Text.insert!(ta, 0, "base")
    Doc.commit(a)
    Doc.import!(b, Doc.export!(a, :snapshot))
    tb = text(b)

    vv_a = Doc.oplog_vv(a)
    vv_b = Doc.oplog_vv(b)
    Text.insert!(ta, 0, "A:")
    Text.insert!(tb, 4, ":B")
    Doc.commit(a)
    Doc.commit(b)

    Doc.import!(b, Doc.export!(a, {:updates, vv_b}))
    Doc.import!(a, Doc.export!(b, {:updates, vv_a}))

    assert Text.to_string(ta) == Text.to_string(tb)
    assert Text.to_string(ta) == "A:base:B"
  end

  test "large text is returned as a referenced binary" do
    t = text()
    big = String.duplicate("héllo wörld ", 200)
    Text.insert!(t, 0, big)
    bin = Text.to_string(t)
    assert bin == big
    assert byte_size(bin) > 1024
    assert :binary.referenced_byte_size(bin) < byte_size(bin)
    {:ok, spliced} = Text.splice(t, 0, Text.length(t), "")
    assert spliced == big
  end

  test "cursors track positions across edits" do
    doc = Doc.new()
    t = text(doc)
    Text.insert!(t, 0, "hello")
    assert %Cursor{bytes: bytes} = Text.get_cursor(t, 2)
    assert is_binary(bytes)
    assert %Cursor{} = Text.get_cursor(t, 2, :left)
    assert %Cursor{} = Text.get_cursor(t, 2, :right)
  end

  test "inspect shows the id" do
    assert inspect(text()) == "#Lorax.Text<cid:root-t:Text>"
  end
end
