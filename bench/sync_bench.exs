# Run with: mix run bench/sync_bench.exs
# Quick run: BENCH_TIME=0.5 BENCH_WARMUP=0.2 mix run bench/sync_bench.exs

time = String.to_float(System.get_env("BENCH_TIME", "2.0"))
warmup = String.to_float(System.get_env("BENCH_WARMUP", "1.0"))

build_doc = fn entries, text_size ->
  doc = Lorax.new_doc()
  {:ok, map} = Lorax.Doc.get_map(doc, "m")
  {:ok, text} = Lorax.Doc.get_text(doc, "t")
  for i <- 1..entries, do: Lorax.Map.put(map, "key#{i}", "value #{i}")
  :ok = Lorax.Text.insert(text, 0, String.duplicate("lorem ipsum ", div(text_size, 12)))
  :ok = Lorax.Doc.commit(doc)
  {doc, text}
end

{doc, big_text} = build_doc.(5_000, 1_000_000)
snapshot = Lorax.Doc.export!(doc)
updates = Lorax.Doc.export!(doc, :updates)

IO.puts("snapshot: #{byte_size(snapshot)} bytes, updates: #{byte_size(updates)} bytes")

edit_doc = Lorax.new_doc()
{:ok, edit_text} = Lorax.Doc.get_text(edit_doc, "t")
{:ok, edit_map} = Lorax.Doc.get_map(edit_doc, "m")
counter = :counters.new(1, [])

Benchee.run(
  %{
    "export snapshot" => fn -> Lorax.Doc.export!(doc) end,
    "export updates" => fn -> Lorax.Doc.export!(doc, :updates) end,
    "import snapshot" => fn -> Lorax.Doc.from_snapshot!(snapshot) end,
    "import updates" => fn -> Lorax.Doc.import!(Lorax.new_doc(), updates) end,
    "text insert" => fn ->
      Lorax.Text.insert(edit_text, 0, "x")
    end,
    "map put" => fn ->
      :counters.add(counter, 1, 1)
      Lorax.Map.put(edit_map, "k#{:counters.get(counter, 1) |> rem(1000)}", "value")
    end,
    "text to_string (1 MB)" => fn -> Lorax.Text.to_string(big_text) end
  },
  time: time,
  warmup: warmup,
  memory_time: 0.5,
  print: [fast_warning: false]
)
