defmodule BothSides.Compiler do
  @moduledoc """
  Elixir -> JS from the debug_info of a compiled module. Takes a function and all that it
  reaches; the standard library (Enum, Map, ...) is compiled from its own beam files.
  What cannot be exact is refused with a reason, along with every function that calls it.
  """
  @natives %{
    :erlang =>
      ~w(*/2 +/1 +/2 ++/2 -/1 -/2 --/2 //2 /=/2 </2 =:=/2 =/=/2 =</2 ==/2 >/2 >=/2 abs/1 atom_to_binary/1 binary_to_atom/1 binary_to_existing_atom/1
      band/2 bor/2 bsl/2 bsr/2 bxor/2 binary_to_integer/1 ceil/1 div/2 element/2 floor/1 trunc/1 round/1 hd/1 tl/1 is_atom/1
      is_binary/1 is_bitstring/1 is_boolean/1 is_float/1 is_function/1 is_function/2 is_integer/1 is_list/1 is_map/1 is_map_key/2 is_number/1 is_tuple/1
      length/1 list_to_tuple/1 map_size/1 max/2 min/2 not/1 rem/2 tuple_size/1 tuple_to_list/1 setelement/3
      iolist_to_binary/1 make_ref/0 integer_to_binary/1 byte_size/1 map_get/2 float/1 append_element/2 xor/2 is_pid/1 is_reference/1 is_port/1),
    :math => ~w(pi/0 sqrt/1 floor/1 ceil/1),
    :lists =>
      ~w(all/2 any/2 flatten/1 foldl/3 foldr/3 foreach/2 keymember/3 keyfind/3 keysort/2 map/2 filter/2 mapfoldl/3 max/1 min/1 sum/1
      member/2 reverse/1 reverse/2 seq/2 seq/3 sort/1 sort/2 usort/1 append/1 append/2 last/1 nth/2 flatmap/2 duplicate/2 delete/2 keydelete/3 keystore/4 zip/2 split/2 nthtail/2 sublist/2 sublist/3),
    :maps =>
      ~w(find/2 fold/3 from_list/1 get/2 get/3 is_key/2 iterator/1 keys/1 merge/2 next/1 put/3 remove/2 to_list/1 update/3
      values/1 map/2 filter/2 without/2 with/2 take/2 from_keys/2),
    :sets =>
      ~w(new/1 add_element/2 del_element/2 from_list/2 is_element/2 size/1 to_list/1 union/2 subtract/2 intersection/2),
    Enumerable => ~w(impl_for/1 count/1 member?/2 reduce/3 slice/1),
    Collectable => [],
    String.Chars => ~w(to_string/1),
    String =>
      ~w(contains?/2 length/1 replace/3 slice/2 slice/3 trim/1 split/1 split/2 starts_with?/2 ends_with?/2 upcase/1 downcase/1 match?/2 at/2 graphemes/1 duplicate/2 to_integer/1 pad_leading/3 valid?/1),
    :binary => ~w(copy/2),
    Regex => ~w(match?/2 run/2 replace/3 split/2),
    Date =>
      ~w(from_iso8601/1 to_iso8601/1 to_string/1 new/3 add/2 diff/2 compare/2 before?/2 after?/2 day_of_week/1 days_in_month/1 beginning_of_month/1 end_of_month/1),
    Integer => ~w(to_string/1 parse/1 floor_div/2 mod/2),
    Atom => ~w(to_string/1),
    Float => ~w(round/2 round/3 to_string/1),
    Access => ~w(get/3 get_and_update/3),
    Enum => ~w(zip/2),
    Kernel => ~w(=~/2 **/2 inspect/1 inspect/2),
    IO => ~w(warn/1 warn_once/3)
  }
  @most 1500
  # libm and V8 differ in the last digit
  @approx ~w(sin/1 cos/1 tan/1 atan/1 atan2/2 asin/1 acos/1 exp/1 log/1 log2/1 log10/1 pow/2)

  def compile(roots, opts \\ []) do
    Process.put(:both_sides_mods, %{})
    Process.put(:both_sides_approx, opts[:approx] || false)
    deny = opts[:deny] || fn _ -> false end
    fns = walk(roots, %{}, deny)
    bad = refuse(fns)
    good = fns |> Map.reject(fn {k, _} -> Map.has_key?(bad, k) end)

    %{fns: good, refused: bad}
  end

  defp walk([], done, _), do: done

  # A rule that reaches this far leans on something the browser should not carry.
  defp walk(left, done, _) when map_size(done) > @most,
    do: Map.new(left, &{&1, {:refused, {:too_many, @most}}}) |> Map.merge(done)

  defp walk([k | rest], done, deny) do
    if Map.has_key?(done, k),
      do: walk(rest, done, deny),
      else:
        (
          r = if deny.(k), do: {:refused, {:server_only, k}}, else: function(k)

          deps =
            case r do
              {:ok, _, d, _} -> d
              _ -> []
            end

          walk(deps ++ rest, Map.put(done, k, r), deny)
        )
  end

  defp refuse(fns) do
    bad = for {k, {:refused, r}} <- fns, into: %{}, do: {k, r}

    rev =
      for {k, {:ok, _, deps, _}} <- fns, d <- deps, reduce: %{} do
        a -> Map.update(a, d, [k], &[k | &1])
      end

    spread(Map.keys(bad), rev, bad)
  end

  defp spread([], _, bad), do: bad

  defp spread([k | q], rev, bad) do
    new = for c <- Enum.uniq(rev[k] || []), not Map.has_key?(bad, c), do: c
    spread(new ++ q, rev, Enum.reduce(new, bad, &Map.put(&2, &1, {:via, k})))
  end

  def why(refused, k) do
    case refused[k] do
      {:via, n} -> why(refused, n)
      r -> {k, r}
    end
  end

  @doc "The line of the call that `reason` is about, in the function `k`; the line of `k` for another reason."
  def line({m, f, a}, reason) do
    clauses = with %{} = all <- defs(m), do: all[{f, a}]

    called =
      case reason do
        {:primitive, m, fa} -> {m, fa}
        {:inexact_math, fa} -> {:math, fa}
        {:calls, {m, f, a}} -> {m, "#{f}/#{a}"}
        _ -> nil
      end

    clauses = clauses || []

    call =
      for {_, _, _, body} <- clauses, reduce: nil do
        nil -> body |> Macro.prewalker() |> Enum.find_value(&at_call(&1, called))
        line -> line
      end

    call || Enum.find_value(clauses, fn {meta, _, _, _} -> meta[:line] end)
  end

  defp at_call({{:., _, [m, f]}, meta, args}, {m, fa}) when is_atom(m) and is_list(args),
    do: if("#{f}/#{length(args)}" == to_string(fa), do: meta[:line])

  # a function of the same module
  defp at_call({f, meta, args}, {_m, fa}) when is_atom(f) and is_list(args),
    do: if("#{f}/#{length(args)}" == to_string(fa), do: meta[:line])

  defp at_call(_node, _called), do: nil

  @doc """
  Which file a function goes to: its module's own, or the shared one when another module needs it
  too. `outs` is `[{module, fns}]`. Returns `{shared, %{module => own}}`, both `%{mfa => compiled}`.
  """
  def layout(outs) do
    all = Enum.reduce(outs, %{}, fn {_, fns}, acc -> Map.merge(acc, fns) end)

    users =
      outs
      |> Enum.flat_map(fn {m, fns} -> for {k, _} <- fns, do: {k, m} end)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    first = for {{m, _, _} = k, ms} <- users, ms != [m], do: k
    shared = reach(first, all, %{})
    {shared, Map.new(outs, fn {m, fns} -> {m, Map.drop(fns, Map.keys(shared))} end)}
  end

  # what a shared function calls is shared: the shared file imports no module's file
  defp reach([], _, seen), do: seen

  defp reach([k | rest], all, seen) do
    if is_map_key(seen, k) do
      reach(rest, all, seen)
    else
      {:ok, _, deps, _} = f = all[k]
      reach(deps ++ rest, all, Map.put(seen, k, f))
    end
  end

  @doc "The JS of `fns`."
  def emit_all(fns, prefix \\ "") do
    atoms = fns |> Enum.flat_map(fn {_, {:ok, _, _, a}} -> a end) |> Enum.uniq() |> Enum.sort()
    body = fns |> Enum.sort() |> Enum.map_join("\n", fn {_, {:ok, js, _, _}} -> prefix <> js end)

    consts =
      for a <- atoms, do: "const #{aname(a)}=/*#__PURE__*/A(#{js_str(Atom.to_string(a))});\n"

    "const {A,T,C,M,NIL}=R;\n#{consts}#{body}\n"
  end

  @doc "The names `fns` need from outside."
  def imports(fns, roots) do
    deps = Enum.flat_map(fns, fn {_, {:ok, _, deps, _}} -> deps end)

    (deps ++ roots)
    |> Enum.uniq()
    |> Enum.reject(&is_map_key(fns, &1))
    |> Enum.map(&name/1)
    |> Enum.sort()
  end

  def js_function(k), do: name(k)

  defp defs(m) do
    mods = Process.get(:both_sides_mods)

    case mods do
      %{^m => d} ->
        d

      _ ->
        d =
          with {:module, _} <- Code.ensure_loaded(m),
               p when is_list(p) and p != [] <- :code.which(m),
               {:ok, {_, [debug_info: {:debug_info_v1, _, {:elixir_v1, i, _}}]}} <-
                 :beam_lib.chunks(p, [:debug_info]) do
            Map.new(i.definitions, fn {fa, _, _, cl} -> {fa, cl} end)
          else
            _ -> nil
          end

        Process.put(:both_sides_mods, Map.put(mods, m, d))
        d
    end
  end

  defp function({m, f, a} = k) do
    case defs(m) do
      nil ->
        {:refused, {:no_source, k}}

      %{{^f, ^a} => clauses} when clauses != [] ->
        for x <- [:buf, :deps, :atoms], do: Process.put(x, [])
        Process.put(:n, 0)
        Process.put(:mod, m)
        Process.put(:cur, {f, a})
        Process.put(:looped, false)
        ps = params(a)

        try do
          js =
            capture(fn ->
              for {_, args, guards, body} <- clauses do
                l = label()
                emit("#{l}:{")

                matching(fn ->
                  Enum.zip(args, ps) |> Enum.each(fn {p, v} -> match(p, v, "break #{l};") end)
                end)

                guards(guards, "break #{l};")
                body(body, :ret)
                emit("}")
              end

              emit("R.noClause();")
            end)

          js = if Process.get(:looped), do: "F:while(true){#{js}}", else: js

          {:ok, "function #{name(k)}(#{Enum.join(ps, ",")}){#{js}}",
           Enum.uniq(Process.get(:deps)), Enum.uniq(Process.get(:atoms))}
        catch
          {:refuse, r} -> {:refused, r}
        end

      _ ->
        {:refused, {:undefined, k}}
    end
  end

  # --- buffer ---
  defp emit(s), do: Process.put(:buf, [s | Process.get(:buf)])

  defp capture(f) do
    old = Process.get(:buf)
    Process.put(:buf, [])
    f.()
    s = Process.get(:buf) |> Enum.reverse() |> Enum.join("\n")
    Process.put(:buf, old)
    s
  end

  # {expression, statements to run before it}
  defp hoist(f) do
    old = Process.get(:buf)
    Process.put(:buf, [])
    e = f.()
    s = Process.get(:buf) |> Enum.reverse() |> Enum.join("\n")
    Process.put(:buf, old)
    {e, s}
  end

  defp fresh(p) do
    n = Process.get(:n)
    Process.put(:n, n + 1)
    "#{p}#{n}"
  end

  defp label, do: fresh("L")

  defp tmp(e),
    do:
      (
        t = fresh("t")
        emit("const #{t}=#{e};")
        t
      )

  defp no(r), do: throw({:refuse, r})
  defp dep(k), do: Process.put(:deps, [k | Process.get(:deps)])
  defp params(0), do: []
  defp params(a), do: Enum.map(1..a, &"p#{&1}")

  defp matching(f),
    do:
      (
        old = Process.get(:seen)
        Process.put(:seen, MapSet.new())
        f.()
        Process.put(:seen, old)
      )

  defp isolated(f),
    do:
      (
        old = Process.get(:cur)
        Process.put(:cur, nil)
        r = f.()
        Process.put(:cur, old)
        r
      )

  # --- names ---
  def name({m, f, a}),
    do:
      "#{m |> inspect() |> String.split(".") |> List.last() |> clean()}_#{clean(f)}_#{a}_#{:erlang.phash2({m, f, a}, 100_000)}"

  defp clean(x), do: String.replace(to_string(x), ~r/[^a-zA-Z0-9]/, "_")
  defp aname(a), do: "a_#{clean(a)}_#{:erlang.phash2(a, 100_000)}"
  defp var(n, meta), do: "#{clean(n)}$#{meta[:version] || no({:var, n})}"

  defp js_str(s),
    do:
      if(String.valid?(s),
        do: s |> JSON.encode!() |> String.replace("\u2028", "\\u2028"),
        else: no(:raw_binary)
      )

  # --- literals ---
  defp lit(true), do: "true"
  defp lit(false), do: "false"
  defp lit(nil), do: "null"

  defp lit(a) when is_atom(a),
    do:
      (
        Process.put(:atoms, [a | Process.get(:atoms)])
        aname(a)
      )

  defp lit(n) when is_integer(n),
    do:
      if(abs(n) <= 9_007_199_254_740_991,
        do: "#{if n < 0, do: "(#{n})", else: n}",
        else: no(:bigint)
      )

  defp lit(f) when is_float(f), do: "R.F(#{f})"
  defp lit(s) when is_binary(s), do: js_str(s)

  # --- body: k = :ret | {:set, name} | :drop ---
  defp done(:ret, e), do: emit("return #{e};")
  defp done({:set, v}, e), do: emit("#{v}=#{e};")
  defp done(:drop, e), do: emit("#{e};")

  defp body({:__block__, _, []}, k), do: done(k, "null")

  defp body({:__block__, _, xs}, k) do
    {init, [last]} = Enum.split(xs, -1)
    Enum.each(init, &body(&1, :drop))
    body(last, k)
  end

  defp body({:case, _, [e, [do: cl]]}, k) do
    v = tmp(expr(e))
    clauses(cl, [v], k, "R.noCase(#{v});")
  end

  defp body({:cond, _, [[do: cl]]}, k) do
    l = label()
    emit("#{l}:{")

    for {:->, _, [[c], b]} <- cl do
      emit("{")
      e = expr(c)
      emit("if(R.truthy(#{e})){")
      body(b, k)
      if(k != :ret, do: emit("break #{l};"))
      emit("}}")
    end

    emit("R.noCond();}")
  end

  defp body({:with, _, args}, k) do
    {steps, [opts]} = Enum.split(args, -1)
    l = label()
    f = label()
    fv = fresh("w")
    els = opts[:else]
    emit("let #{fv};#{l}:{#{f}:{")

    for s <- steps do
      case s do
        {:<-, _, [p, e]} ->
          v = tmp(expr(e))

          {p, g} =
            case p do
              {:when, _, [p, g]} -> {p, [g]}
              p -> {p, []}
            end

          fail = "{#{fv}=#{v};break #{f};}"
          matching(fn -> match(p, v, fail) end)
          guards(g, fail)

        other ->
          body(other, :drop)
      end
    end

    if els, do: isolated_if(k, fn -> body(opts[:do], k) end), else: body(opts[:do], k)
    if k != :ret, do: emit("break #{l};")
    emit("}")
    if els, do: clauses(els, [fv], k, "R.noCase(#{fv});"), else: done(k, fv)
    emit("}")
  end

  defp body({:try, _, [opts]}, k) do
    if Keyword.keys(opts) -- [:do, :rescue] != [], do: no(:try_catch_after)

    isolated(fn ->
      emit("try{")
      body(opts[:do], k)
      emit("}catch(e){R.rescuable(e);")

      case opts[:rescue] do
        [{:->, _, [[{:_, _, c}], b]}] when is_atom(c) -> body(b, k)
        _ -> no(:rescue_pattern)
      end

      emit("}")
    end)
  end

  defp body({:=, _, [p, e]}, k) do
    v = tmp(expr(e))
    matching(fn -> match(p, v, "R.noMatch(#{v});") end)
    if k != :drop, do: done(k, v)
  end

  defp body({f, _, args} = ast, :ret) when is_atom(f) and is_list(args) do
    if Process.get(:cur) == {f, length(args)} and
         f not in [:%{}, :{}, :%, :<<>>, :fn, :&, :for, :^, :|] do
      vs = Enum.map(args, &tmp(expr(&1)))
      Process.put(:looped, true)

      sets =
        Enum.zip(params(length(args)), vs) |> Enum.map_join("", fn {p, v} -> "#{p}=#{v};" end)

      emit(sets <> "continue F;")
    else
      emit("return #{expr(ast)};")
    end
  end

  defp body(ast, k), do: done(k, expr(ast))
  defp isolated_if(_, f), do: f.()

  defp clauses(cl, vs, k, none) do
    l = label()
    emit("#{l}:{")

    for {:->, _, [ps, b]} <- cl do
      {ps, g} = split_when(ps)
      c = label()
      emit("#{c}:{")

      matching(fn ->
        Enum.zip(ps, vs) |> Enum.each(fn {p, v} -> match(p, v, "break #{c};") end)
      end)

      guards(g, "break #{c};")
      body(b, k)
      if(k != :ret, do: emit("break #{l};"))
      emit("}")
    end

    emit(none <> "}")
  end

  defp split_when([{:when, _, xs}]),
    do:
      (
        {ps, [g]} = Enum.split(xs, -1)
        {ps, flat_when(g)}
      )

  defp split_when(ps), do: {ps, []}
  defp flat_when({:when, _, [a, b]}), do: flat_when(a) ++ flat_when(b)
  defp flat_when(g), do: [g]

  defp guards([], _), do: :ok

  defp guards(gs, fail) do
    es =
      Enum.map(Enum.flat_map(gs, &flat_when/1), fn g ->
        {e, h} = hoist(fn -> expr(g) end)
        "R.guard(()=>{#{h}return #{e}})"
      end)

    emit("if(!(#{Enum.join(es, "||")}))#{fail}")
  end

  # --- patterns ---
  defp match({:_, _, c}, _, _) when is_atom(c), do: :ok

  defp match({n, meta, c}, v, fail) when is_atom(n) and is_atom(c) do
    x = var(n, meta)

    if MapSet.member?(Process.get(:seen), x),
      do: emit("if(!R.eq(#{x},#{v}))#{fail}"),
      else:
        (
          Process.put(:seen, MapSet.put(Process.get(:seen), x))
          emit("const #{x}=#{v};")
        )
  end

  defp match({:=, _, [a, b]}, v, fail),
    do:
      (
        match(a, v, fail)
        match(b, v, fail)
      )

  defp match({:^, _, [{n, meta, _}]}, v, fail), do: emit("if(!R.eq(#{var(n, meta)},#{v}))#{fail}")
  defp match({:{}, _, xs}, v, fail), do: tuple(xs, v, fail)
  defp match({a, b}, v, fail), do: tuple([a, b], v, fail)
  defp match([], v, fail), do: emit("if(#{v}!==NIL)#{fail}")
  defp match([{:|, _, [h, t]}], v, fail), do: cons(h, t, v, fail)
  defp match([h | t], v, fail), do: cons(h, t, v, fail)

  defp match({:%{}, _, kvs}, v, fail) do
    emit("if(!(#{v} instanceof M))#{fail}")

    for {k, p} <- kvs do
      key =
        case k do
          {:^, _, [{n, m, _}]} -> var(n, m)
          k -> expr(k)
        end

      t = tmp("R.mget(#{v},#{key})")
      emit("if(#{t}===undefined)#{fail}")
      match(p, t, fail)
    end
  end

  defp match({:%, _, [s, {:%{}, _, kvs}]}, v, fail),
    do: match({:%{}, [], [{:__struct__, s} | kvs]}, v, fail)

  defp match({:<<>>, _, segs}, v, fail) do
    emit("if(typeof #{v}!=='string')#{fail}")
    seg(segs, v, fail)
  end

  defp match(f, v, fail) when is_float(f), do: emit("if(!R.eq(#{v},#{lit(f)}))#{fail}")

  defp match(x, v, fail) when is_atom(x) or is_number(x) or is_binary(x),
    do: emit("if(#{v}!==#{lit(x)})#{fail}")

  defp match(p, _, _), do: no({:pattern, Macro.to_string(p)})

  defp seg([], v, fail), do: emit("if(#{v}!=='')#{fail}")

  defp seg([{:"::", _, [s, {:binary, _, _}]} | r], v, fail) when is_binary(s) do
    emit("if(!#{v}.startsWith(#{lit(s)}))#{fail}")

    seg(
      r,
      tmp("#{v}.slice(#{div(byte_size(:unicode.characters_to_binary(s, :utf8, :utf16)), 2)})"),
      fail
    )
  end

  defp seg([{:"::", _, [p, {:binary, _, c}]}], v, fail) when c in [nil, []], do: match(p, v, fail)

  defp seg([{:"::", _, [p, {:utf8, _, _}]} | r], v, fail) do
    emit("if(#{v}==='')#{fail}")
    c = tmp("#{v}.codePointAt(0)")
    match(p, c, fail)
    seg(r, tmp("#{v}.slice(#{c}>65535?2:1)"), fail)
  end

  defp seg(_, _, _), do: no(:bitstring_pattern)

  defp tuple(xs, v, fail) do
    emit("if(!(#{v} instanceof T)||#{v}.a.length!==#{length(xs)})#{fail}")
    for {p, i} <- Enum.with_index(xs), do: sub(p, "#{v}.a[#{i}]", fail)
  end

  defp cons(h, t, v, fail),
    do:
      (
        emit("if(!(#{v} instanceof C))#{fail}")
        sub(h, "#{v}.h", fail)
        sub(t, "#{v}.t", fail)
      )

  defp sub({:_, _, c}, _, _) when is_atom(c), do: :ok
  defp sub({n, _, c} = p, e, f) when is_atom(n) and is_atom(c), do: match(p, e, f)
  defp sub(p, e, f), do: match(p, tmp(e), f)

  # --- expressions ---
  defp expr(x) when is_atom(x) or is_number(x) or is_binary(x), do: lit(x)
  defp expr([]), do: "NIL"

  defp expr(xs) when is_list(xs) do
    case List.last(xs) do
      {:|, _, [h, t]} ->
        hs = Enum.map(Enum.drop(xs, -1) ++ [h], &expr/1)
        "R.cons([#{Enum.join(hs, ",")}],#{expr(t)})"

      _ ->
        "R.list([#{Enum.map_join(xs, ",", &expr/1)}])"
    end
  end

  defp expr({a, b}), do: "new T([#{expr(a)},#{expr(b)}])"
  defp expr({:{}, _, xs}), do: "new T([#{Enum.map_join(xs, ",", &expr/1)}])"
  defp expr({:%{}, _, [{:|, _, [m, kvs]}]}), do: "R.mupd(#{expr(m)},[#{pairs(kvs)}])"

  defp expr({:%{}, _, [{:__struct__, Regex} | kvs]}) do
    case BothSides.Regex.translate(kvs[:source], kvs[:opts]) do
      {:ok, source, flags, mode} ->
        "R.regex(#{js_str(source)},#{js_str(flags)},#{js_str(mode)})"

      {:error, reason} ->
        no({:regex, kvs[:source], reason})
    end
  end

  defp expr({:%{}, _, kvs}), do: "R.map([#{pairs(kvs)}])"

  defp expr({:%, _, [s, {:%{}, _, [{:|, _, [m, kvs]}]}]}) when is_atom(s),
    do: "R.mupd(R.isStruct(#{expr(m)},#{lit(s)}),[#{pairs(kvs)}])"

  defp expr({:%, _, [s, {:%{}, _, kvs}]}) when is_atom(s) do
    base =
      if function_exported?(s, :__struct__, 0), do: Map.from_struct(s.__struct__()), else: %{}

    miss = Map.drop(base, Keyword.keys(kvs)) |> Macro.escape() |> then(fn {:%{}, _, l} -> l end)
    expr({:%{}, [], [{:__struct__, s} | kvs ++ miss]})
  end

  defp expr({:<<>>, _, segs}) do
    parts =
      Enum.map(segs, fn
        {:"::", _, [e, {:binary, _, c}]} when c in [nil, []] -> "R.bin(#{expr(e)})"
        {:"::", _, [e, {:utf8, _, _}]} -> "String.fromCodePoint(#{expr(e)})"
        _ -> no(:bitstring)
      end)

    if parts == [], do: "''", else: "(#{Enum.join(["''" | parts], "+")})"
  end

  defp expr({:fn, _, cl}) do
    {:->, _, [ps0, _]} = hd(cl)
    n = length(elem(split_when(ps0), 0))
    ps = for _ <- List.duplicate(0, n), do: fresh("q")
    js = isolated(fn -> capture(fn -> clauses(cl, ps, :ret, "R.noClause();") end) end)
    "((#{Enum.join(ps, ",")})=>{#{js}})"
  end

  defp expr({:&, _, [{:/, _, [{{:., _, [m, f]}, _, _}, a]}]}) when is_atom(m),
    do:
      (
        ps = params(a)
        "((#{Enum.join(ps, ",")})=>#{remote(m, f, a, ps)})"
      )

  defp expr({:&, _, [{:/, _, [{f, _, c}, a]}]}) when is_atom(f) and is_atom(c),
    do:
      (
        ps = params(a)
        "((#{Enum.join(ps, ",")})=>#{remote(Process.get(:mod), f, a, ps)})"
      )

  defp expr({:for, _, args}), do: comp(args)

  defp expr({f, _, _} = ast) when f in [:case, :cond, :with, :try, :__block__, :=] do
    t = fresh("r")
    emit("let #{t};")
    body(ast, {:set, t})
    t
  end

  defp expr({{:., _, [:erlang, op]}, _, [a, b]}) when op in [:andalso, :orelse] do
    x = expr(a)
    {y, h} = hoist(fn -> expr(b) end)
    j = if op == :andalso, do: "&&", else: "||"

    if h == "",
      do: "(R.bool(#{x})#{j}#{y})",
      else:
        (
          t = fresh("r")
          emit("let #{t}=R.bool(#{x});if(#{if op == :orelse, do: "!"}#{t}){#{h}\n#{t}=#{y};}")
          t
        )
  end

  defp expr({{:., _, [:erlang, :error]}, _, [e | _]}),
    do:
      (
        _ = e
        "R.raise()"
      )

  defp expr({{:., _, [:erlang, :raise]}, _, _}), do: no(:reraise)

  defp expr({{:., _, [m, f]}, _, args}) when is_atom(m) and is_atom(f),
    do: remote(m, f, length(args), Enum.map(args, &expr/1))

  defp expr({{:., _, [f]}, _, args}),
    do:
      (
        g = expr(f)
        "R.fun(#{g},#{length(args)})(#{Enum.map_join(args, ",", &expr/1)})"
      )

  defp expr({{:., _, [e, f]}, meta, []}) when is_atom(f),
    do: if(meta[:no_parens], do: "R.dot(#{expr(e)},#{lit(f)})", else: "R.dyn()")

  # module.fun(...): the module is known only at run time, so the refusal comes then too
  defp expr({{:., _, [_, f]}, _, _}) when is_atom(f), do: "R.dyn()"
  defp expr({{:., _, _}, _, _}), do: no(:dynamic_call)
  defp expr({n, meta, c}) when is_atom(n) and is_atom(c), do: var(n, meta)

  defp expr({:super, meta, args}) when is_list(args) do
    case meta[:super] do
      {_, f} -> remote(Process.get(:mod), f, length(args), Enum.map(args, &expr/1))
      _ -> no(:super)
    end
  end

  defp expr({f, _, _}) when f in [:receive, :quote, :^], do: no(f)

  defp expr({f, _, args}) when is_atom(f) and is_list(args),
    do: remote(Process.get(:mod), f, length(args), Enum.map(args, &expr/1))

  defp expr(x), do: no({:expr, inspect(x, limit: 5)})

  defp pairs(kvs), do: Enum.map_join(kvs, ",", fn {k, v} -> "[#{expr(k)},#{expr(v)}]" end)

  defp remote(m, f, a, args) do
    fa = "#{f}/#{a}"

    cond do
      fa in (@natives[m] || []) ->
        "R.#{native(m, f, a)}(#{Enum.join(args, ",")})"

      m == :math and fa in @approx ->
        if Process.get(:both_sides_approx),
          do: "R.math(#{js_str(to_string(f))},#{Enum.join(args, ",")})",
          else: no({:inexact_math, f})

      m in [:erlang, :math, :lists, :maps, :sets, Enumerable, Collectable, String.Chars] ->
        no({:primitive, m, fa})

      true ->
        dep({m, f, a})
        "#{name({m, f, a})}(#{Enum.join(args, ",")})"
    end
  end

  @ops %{
    +: "add",
    -: "sub",
    *: "mul",
    /: "fdiv",
    ++: "append",
    --: "subtract",
    ==: "eqn",
    "/=": "nen",
    "=:=": "eq",
    "=/=": "ne",
    <: "lt",
    >: "gt",
    "=<": "le",
    >=: "ge"
  }
  def native(:erlang, op, a) when is_map_key(@ops, op),
    do: @ops[op] <> if(a == 1, do: "1", else: "")

  def native(Kernel, :=~, 2), do: "string_match_2"

  def native(Kernel, :**, 2),
    do: if(Process.get(:both_sides_approx), do: "pow_approx", else: "pow_strict")

  def native(m, f, a),
    do:
      "#{m |> inspect() |> String.replace(["Elixir.", ":", "."], "") |> String.downcase()}_#{String.replace(to_string(f), "?", "")}_#{a}"

  defp comp(args) do
    {gens, [opts]} = Enum.split(args, -1)
    if opts[:uniq], do: no(:for_uniq)
    r = fresh("r")
    red = Keyword.has_key?(opts, :reduce)
    emit(if red, do: "let #{r}=#{expr(opts[:reduce])};", else: "const #{r}=[];")
    into = if opts[:into], do: tmp(expr(opts[:into]))

    isolated(fn ->
      gen(gens, "", fn ->
        if red,
          do: clauses(opts[:do], [tmp(r)], {:set, r}, "R.noCase();"),
          else:
            (
              t = fresh("r")
              emit("let #{t};")
              body(opts[:do], {:set, t})
              emit("#{r}.push(#{t});")
            )
      end)
    end)

    cond do
      red -> r
      into -> "R.into(#{into},#{r})"
      true -> "R.list(#{r})"
    end
  end

  defp gen([], _, f), do: f.()

  defp gen([{:<-, _, [p, e]} | rest], _, f) do
    src = tmp(expr(e))
    l = label()
    v = fresh("g")

    {p, g} =
      case p do
        {:when, _, [p, g]} -> {p, [g]}
        p -> {p, []}
      end

    emit("#{l}:for(const #{v} of R.iter(#{src})){")
    matching(fn -> match(p, v, "continue #{l};") end)
    guards(g, "continue #{l};")
    gen(rest, l, f)
    emit("}")
  end

  defp gen([{:<<>>, _, _} | _], _, _), do: no(:bitstring_generator)

  defp gen([{:=, _, _} = e | rest], l, f),
    do:
      (
        body(e, :drop)
        gen(rest, l, f)
      )

  defp gen([filter | rest], l, f),
    do:
      (
        e = expr(filter)
        emit("if(!R.truthy(#{e}))continue #{l};")
        gen(rest, l, f)
      )
end
