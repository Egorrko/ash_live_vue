defmodule BothSides.Parity do
  @moduledoc """
  Runs every shared function of a module on random arguments here and in Node, and compares.

      test "the browser answers as the server does" do
        BothSides.Parity.check!(Shop.Transfer)
      end

  Arguments come from the `@spec`, with the numbers and texts written in the module mixed in, so
  the edges of `amount > 60` are hit. `samples: ["a@b.io"]` adds texts to start from; `runs:`
  is the number of calls per function (1000). A case that chance rarely hits is given whole:
  `cases: [split: [[100, [{"a", 60}, {"b", 40}]]]]`.

  A call that the browser declines (it cannot answer exactly) fails too; with `refusals: true` it is
  only counted. Returns `%{function => %{runs: n, raised: n, refused: n}}`, `raised` — on both sides.
  """

  def check!(module, opts \\ []) do
    runs = opts[:runs] || 1000
    :rand.seed(:exsss, opts[:seed] || {1, 2, 3})
    literals = literals(module)

    seeds = %{
      numbers: Enum.filter(literals, &is_integer/1),
      texts: (opts[:samples] || []) ++ Enum.filter(literals, &is_binary/1)
    }

    dir = Path.join(System.tmp_dir!(), "both_sides_#{System.unique_integer([:positive])}")

    try do
      case BothSides.Gen.write([module], dir, :none) do
        [] -> :ok
        problems -> raise ArgumentError, Enum.map_join(problems, "\n", &elem(&1, 2))
      end

      cases =
        for {name, arity, _} <- module.__both_sides__(), arity > 0 do
          {args, _, _} = BothSides.Types.spec(module, name, arity)
          codecs = Enum.map(args, &elem(&1, 1))

          given =
            for args <- (opts[:cases] || [])[name] || [],
                do: Enum.map(args, &{BothSides.Gen.plain(&1), &1})

          {name, given ++ for(_ <- 1..runs, do: Enum.map(codecs, &gen(&1, seeds)))}
        end

      answers = node(dir, module, cases)

      for {{name, calls}, answers} <- Enum.zip(cases, answers), into: %{} do
        {name, compare(module, name, calls, answers, opts[:refusals] == true)}
      end
    after
      File.rm_rf!(dir)
    end
  end

  defp compare(module, name, calls, answers, refusals?) do
    results =
      for {call, js} <- Enum.zip(calls, answers) do
        {plain, terms} = Enum.unzip(call)

        here =
          try do
            ["ok", module |> apply(name, terms) |> BothSides.Gen.plain()]
          rescue
            _ -> ["raised"]
          end

        cond do
          js == ["refused"] and refusals? -> :refused
          here == js -> if here == ["raised"], do: :raised, else: :same
          true -> {:differ, plain, here, js}
        end
      end

    case for({:differ, _, _, _} = d <- results, do: d) do
      [] ->
        %{
          runs: length(results),
          raised: Enum.count(results, &(&1 == :raised)),
          refused: Enum.count(results, &(&1 == :refused))
        }

      differ ->
        shown =
          differ
          |> Enum.sort_by(fn {_, plain, _, _} -> plain |> JSON.encode!() |> byte_size() end)
          |> Enum.take(3)
          |> Enum.map_join("\n", fn {_, plain, here, js} ->
            "  #{name}(#{Enum.map_join(plain, ", ", &JSON.encode!/1)})\n    server:  #{show(here)}\n    browser: #{show(js)}"
          end)

        raise "#{inspect(module)}.#{name}: #{length(differ)} of #{length(results)} answers differ\n#{shown}"
    end
  end

  defp show(["ok", x]) do
    JSON.encode!(x)
  rescue
    # half a character: a regex without /u cuts bytes
    _ -> inspect(x) <> " (not valid text)"
  end

  defp show([x | _]), do: x

  defp node(dir, module, cases) do
    file = Path.join(dir, "cases.json")

    calls =
      for {name, calls} <- cases,
          do: [
            BothSides.Gen.js_name(name),
            Enum.map(calls, fn c -> Enum.map(c, &elem(&1, 0)) end)
          ]

    File.write!(file, JSON.encode!(calls))
    File.write!(Path.join(dir, "package.json"), ~s({"type":"module"}))

    File.write!(Path.join(dir, "run.js"), """
    import { readFileSync, writeFileSync } from "node:fs"
    import * as m from "./#{BothSides.Gen.path(module, :none)}.js"
    import { Refuse, Raise } from "./runtime.js"
    const out = JSON.parse(readFileSync("#{file}", "utf8")).map(([name, calls]) => calls.map(args => {
      try { return ["ok", m[name](...args)] }
      catch (e) { return e instanceof Refuse ? ["refused"] : e instanceof Raise ? ["raised"] : ["broken: " + e] }
    }))
    writeFileSync("#{file}", JSON.stringify(out))
    """)

    case System.cmd("node", [Path.join(dir, "run.js")], stderr_to_stdout: true) do
      {_, 0} -> file |> File.read!() |> JSON.decode!()
      {text, _} -> raise "node failed:\n" <> text
    end
  end

  defp literals(module) do
    {:ok, {_, [debug_info: {_, _, {_, info, _}}]}} =
      :beam_lib.chunks(:code.which(module), [:debug_info])

    {_, found} =
      Macro.prewalk(Enum.map(info.definitions, &strip/1), [], fn
        x, acc when (is_integer(x) and abs(x) < 1_000_000_000) or is_binary(x) -> {x, [x | acc]}
        x, acc -> {x, acc}
      end)

    found |> Enum.uniq() |> Enum.filter(&(is_integer(&1) or String.valid?(&1)))
  end

  defp strip({{:__both_sides__, 0}, _, _, _}), do: []

  defp strip({_, _, _, clauses}),
    do: for({_, args, guards, body} <- clauses, do: Macro.prewalk([args, guards, body], &bare/1))

  defp bare({a, meta, c}) when is_list(meta), do: {a, [], c}
  defp bare(x), do: x

  # {plain JS value, the same as an Elixir term}
  defp gen("json", s) do
    case :rand.uniform(6) do
      1 -> same(nil)
      2 -> same(true)
      3 -> gen("integer", s)
      4 -> gen("string", s)
      5 -> gen(["list", "integer"], s)
      6 -> gen(["record", "string", "integer"], s)
    end
  end

  defp gen("null", _), do: same(nil)
  defp gen("integer", s), do: same(int(s))
  defp gen("non_neg_integer", s), do: same(abs(int(s)))
  defp gen("pos_integer", s), do: same(max(abs(int(s)), 1))
  defp gen("neg_integer", s), do: same(min(-abs(int(s)), -1))

  defp gen("number", s),
    do: if(:rand.uniform(2) == 1, do: gen("integer", s), else: gen("float", s))

  defp gen("float", s) do
    f = int(s) + Enum.random([0.0, 0.5, 0.1, 0.25, :rand.uniform()])
    # JS has one kind of number: 2.0 arrives as 2
    if f == trunc(f), do: {trunc(f), f + 0.0}, else: same(f)
  end

  defp gen("boolean", _), do: same(:rand.uniform(2) == 1)
  defp gen("string", s), do: same(text(s))
  defp gen("atom", _), do: Enum.random([{"ok", :ok}, {"error", :error}, {"other", :other}])

  defp gen("date", _) do
    d = Date.add(~D[2026-03-01], :rand.uniform(2000) - 1000)
    {Date.to_iso8601(d), d}
  end

  defp gen(["is", x], _), do: same(x)
  defp gen(["atom", a], _), do: {to_string(a), a}

  defp gen(["range", a, b], s),
    do: same(Enum.random([a, b, Enum.random(a..b), int(s) |> max(a) |> min(b)]))

  defp gen(["union" | members], s), do: gen(Enum.random(members), s)
  defp gen(["list", t], s), do: unzip(for _ <- 1..(:rand.uniform(5) - 1)//1, do: gen(t, s))

  defp gen(["tuple" | ts], s) do
    {plain, terms} = unzip(Enum.map(ts, &gen(&1, s)))
    {plain, List.to_tuple(terms)}
  end

  defp gen(["record", k, v], s) do
    pairs = for _ <- 1..(:rand.uniform(4) - 1)//1, do: {gen(k, s), gen(v, s)}

    {Map.new(pairs, fn {{k, _}, {v, _}} -> {k, v} end),
     Map.new(pairs, fn {{_, k}, {_, v}} -> {k, v} end)}
  end

  defp gen(["map", struct, fields], s) do
    fields =
      for [key, required, t] <- fields, required or :rand.uniform(3) > 1, do: {key, gen(t, s)}

    term = Map.new(fields, fn {k, {_, v}} -> {k, v} end)

    {Map.new(fields, fn {k, {v, _}} -> {to_string(k), v} end),
     if(struct, do: Map.put(term, :__struct__, struct), else: term)}
  end

  defp same(x), do: {x, x}
  defp unzip(pairs), do: Enum.unzip(pairs)

  defp int(s) do
    case :rand.uniform(4) do
      1 -> :rand.uniform(7) - 3
      2 -> :rand.uniform(2000) - 500
      _ when s.numbers != [] -> Enum.random(s.numbers) + :rand.uniform(3) - 2
      _ -> :rand.uniform(200) - 50
    end
  end

  @bits [
    "a",
    "Z",
    "b",
    "ё",
    "Ж",
    "é",
    "1",
    "0",
    "7",
    " ",
    "  ",
    "\t",
    "\n",
    "\u00A0",
    "@",
    ".",
    "-",
    "_",
    ",",
    "/",
    "+",
    ":",
    "🙂",
    "👨‍👩‍👧",
    "̈"
  ]
  defp text(s) do
    base = if s.texts != [] and :rand.uniform(4) > 1, do: Enum.random(s.texts), else: ""
    Enum.reduce(1..(:rand.uniform(5) - 1)//1, base, fn _, t -> mutate(t) end)
  end

  defp mutate(t) do
    at = :rand.uniform(String.length(t) + 1) - 1
    {a, b} = String.split_at(t, at)

    case :rand.uniform(3) do
      1 -> a <> String.slice(b, 1..-1//1)
      _ -> a <> Enum.random(@bits) <> b
    end
  end
end
