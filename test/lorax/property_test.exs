defmodule Lorax.PropertyTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Lorax.Doc

  defp op do
    key = member_of(~w(a b c d))
    str = string(Enum.concat([?a..?z, [?\s, ?é, ?語]]), min_length: 1, max_length: 8)

    one_of([
      tuple({constant(:map_put), key, one_of([integer(), str, boolean()])}),
      tuple({constant(:map_delete), key}),
      tuple({constant(:text_insert), non_negative_integer(), str}),
      tuple({constant(:text_delete), non_negative_integer(), integer(1..4)}),
      tuple({constant(:list_insert), non_negative_integer(), integer()}),
      tuple({constant(:list_delete), non_negative_integer()}),
      constant(:commit)
    ])
  end

  defp replica do
    doc = Doc.new()

    %{
      doc: doc,
      map: Doc.get_map!(doc, "m"),
      text: Doc.get_text!(doc, "t"),
      list: Doc.get_list!(doc, "l")
    }
  end

  defp apply_op(r, {:map_put, k, v}), do: Lorax.Map.put!(r.map, k, v)
  defp apply_op(r, {:map_delete, k}), do: Lorax.Map.delete!(r.map, k)

  defp apply_op(r, {:text_insert, p, s}) do
    Lorax.Text.insert!(r.text, rem(p, Lorax.Text.length(r.text) + 1), s)
  end

  defp apply_op(r, {:text_delete, p, n}) do
    case Lorax.Text.length(r.text) do
      0 ->
        :ok

      len ->
        pos = rem(p, len)
        Lorax.Text.delete!(r.text, pos, min(n, len - pos))
    end
  end

  defp apply_op(r, {:list_insert, p, v}) do
    Lorax.List.insert!(r.list, rem(p, Lorax.List.size(r.list) + 1), v)
  end

  defp apply_op(r, {:list_delete, p}) do
    case Lorax.List.size(r.list) do
      0 -> :ok
      len -> Lorax.List.delete!(r.list, rem(p, len), 1)
    end
  end

  defp apply_op(r, :commit), do: Doc.commit(r.doc)

  defp run(r, ops) do
    Enum.each(ops, &apply_op(r, &1))
    Doc.commit(r.doc)
  end

  defp sync(a, b) do
    Doc.import!(b, Doc.export!(a, {:updates, Doc.oplog_vv(b)}))
    Doc.import!(a, Doc.export!(b, {:updates, Doc.oplog_vv(a)}))
  end

  property "replicas converge after exchanging updates" do
    check all(
            ops_a <- list_of(op(), max_length: 40),
            ops_b <- list_of(op(), max_length: 40),
            more_a <- list_of(op(), max_length: 15),
            more_b <- list_of(op(), max_length: 15),
            max_runs: 60
          ) do
      a = replica()
      b = replica()

      run(a, ops_a)
      run(b, ops_b)
      sync(a.doc, b.doc)
      assert Doc.get_deep_value(a.doc) == Doc.get_deep_value(b.doc)

      run(a, more_a)
      run(b, more_b)
      sync(a.doc, b.doc)

      value = Doc.get_deep_value(a.doc)
      assert value == Doc.get_deep_value(b.doc)
      assert Doc.oplog_vv(a.doc) == Doc.oplog_vv(b.doc)

      restored = Doc.from_snapshot!(Doc.export!(a.doc))
      assert Doc.get_deep_value(restored) == value

      via_updates = replica().doc
      Doc.import!(via_updates, Doc.export!(b.doc, :updates))
      assert Doc.get_deep_value(via_updates) == value
    end
  end
end
