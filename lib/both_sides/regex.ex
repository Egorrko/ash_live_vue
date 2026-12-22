defmodule BothSides.Regex do
  @moduledoc false
  # PCRE -> JS. Without /u a pattern sees bytes, so the runtime hands it a string of bytes; with
  # /u it sees code points. What JS would read differently is refused at compile time.

  @word "\\p{L}\\p{N}\\p{Mn}\\p{Pc}"
  @space "\\t-\\r\\x85\\u180e\\p{Z}"

  @doc "{:ok, js_source, js_flags, mode} or {:error, reason}"
  def translate(source, opts) do
    opts = List.wrap(opts)
    known = [:unicode, :ucp, :caseless, :multiline, :dotall, {:newline, :anycrlf}]
    if opts -- known != [], do: throw({:regex, "the options #{inspect(opts -- known)}"})

    st = %{
      u: :unicode in opts,
      i: :caseless in opts,
      m: :multiline in opts,
      s: :dotall in opts
    }

    chars = if st.u, do: String.to_charlist(source), else: :binary.bin_to_list(source)

    {:ok, chars |> top(st, []) |> Enum.reverse() |> IO.iodata_to_binary(),
     if(st.u, do: if(st.i, do: "iu", else: "u"), else: ""), if(st.u, do: "text", else: "bytes")}
  catch
    {:regex, reason} -> {:error, reason}
  end

  defp no(what), do: throw({:regex, what})

  defp top([], _, out), do: out
  defp top([?\\ | r], st, out), do: escape(r, st, out)

  defp top([?[ | r], st, out) do
    {neg, r} = if match?([?^ | _], r), do: {"^", tl(r)}, else: {"", r}
    # a leading ] is a literal
    {first, r} = if match?([?] | _], r), do: {[{:chr, ?]}], tl(r)}, else: {[], r}
    {items, r} = class(r, st, first)
    top(r, st, [["[", neg, Enum.map(items, &item(&1, st)), "]"] | out])
  end

  defp top([?. | r], st, out), do: top(r, st, [if(st.s, do: "[^]", else: "[^\\n]") | out])

  defp top([?^ | r], st, out),
    do: top(r, st, [if(st.m, do: "(?:(?<![^])|(?<=\\n)(?=[^]))", else: "(?<![^])") | out])

  defp top([?$ | r], st, out) do
    if st.s, do: no("$ together with the option s")
    top(r, st, [if(st.m, do: "(?=\\n|(?![^]))", else: "(?=\\n?(?![^]))") | out])
  end

  defp top([?(, ?? | r], st, out) do
    case r do
      [c | r] when c in [?:, ?=, ?!] -> top(r, st, [["(?", c] | out])
      [?<, c | r] when c in [?=, ?!] -> top(r, st, [["(?<", c] | out])
      [?<, c | r] when c in ?a..?z or c in ?A..?Z or c == ?_ -> name([c | r], st, ["(?<" | out])
      _ -> no("the group (?#{List.to_string(Enum.take(r, 2))}")
    end
  end

  defp top([?(, ?* | _], _, _), do: no("a verb (*...)")
  defp top([c | r], st, out) when c in [?(, ?), ?|], do: top(r, st, [<<c>> | out])
  defp top([c | r], st, out) when c in [?*, ?+, ??], do: lazy(r, st, [<<c>> | out])

  defp top([?{ | r] = all, st, out) do
    text = r |> Enum.take(12) |> Enum.map(&if(&1 < 128, do: &1, else: ?~)) |> List.to_string()

    cond do
      m = Regex.run(~r/^\d+(,\d*)?\}/, text) ->
        lazy(Enum.drop(r, String.length(hd(m))), st, [["{", hd(m)] | out])

      Regex.match?(~r/^\s*,?\s*\d/, text) ->
        no("the quantifier #{List.to_string(Enum.take(all, 5))}")

      true ->
        top(r, st, [chr(?{, st) | out])
    end
  end

  defp top([c | r], st, out), do: top(r, st, [chr(c, st) | out])

  defp name(r, st, out) do
    {name, [_ | r]} = Enum.split_while(r, &(&1 != ?>))
    top(r, st, [[name, ">"] | out])
  end

  defp lazy([?? | r], st, out), do: top(r, st, ["?" | out])
  defp lazy([?+ | _], _, _), do: no("a possessive quantifier")
  defp lazy(r, st, out), do: top(r, st, out)

  defp escape([c | r], %{u: true} = st, out) when c in ~c"WS",
    do: top(r, st, [["[^", set(c + 32, st), "]"] | out])

  defp escape([c | r], st, out) when c in ~c"dwsDWS",
    do: top(r, st, [["[", set(c, st), "]"] | out])

  defp escape([?b | r], st, out), do: top(r, st, [boundary(st) | out])
  defp escape([?B | r], st, out), do: top(r, st, [["(?!", boundary(st), ")"] | out])
  defp escape([?A | r], st, out), do: top(r, st, ["(?<![^])" | out])
  defp escape([?z | r], st, out), do: top(r, st, ["(?![^])" | out])
  defp escape([?Z | r], st, out), do: top(r, st, ["(?=\\n?(?![^]))" | out])

  defp escape(r, st, out) do
    case char(r, st) do
      {{:chr, c}, r} -> top(r, st, [chr(c, st) | out])
      {{:raw, s}, r} -> top(r, st, [["[", s, "]"] | out])
    end
  end

  defp boundary(st) do
    w = ["[", set(?w, st), "]"]
    ["(?:(?<=", w, ")(?!", w, ")|(?<!", w, ")(?=", w, "))"]
  end

  # an escaped character, inside a class or out of it
  defp char([?n | r], _), do: {{:chr, ?\n}, r}
  defp char([?t | r], _), do: {{:chr, ?\t}, r}
  defp char([?r | r], _), do: {{:chr, ?\r}, r}
  defp char([?f | r], _), do: {{:chr, ?\f}, r}
  defp char([?e | r], _), do: {{:chr, ?\e}, r}

  defp char([?x, ?{ | r], st) do
    {hex, r} = Enum.split_while(r, &(&1 != ?}))
    c = hex(hex)
    if !st.u and c > 255, do: no("\\x{...} above 255 without the option u")
    {{:chr, c}, tl(r)}
  end

  defp char([?x, a, b | r], _), do: {{:chr, hex([a, b])}, r}

  defp char([p | r], %{u: true}) when p in [?p, ?P] do
    {name, r} =
      case r do
        [?{ | r] ->
          {name, [_ | r]} = Enum.split_while(r, &(&1 != ?}))
          {List.to_string(name), r}

        [c | r] ->
          {<<c>>, r}
      end

    if name not in ~w(L Ll Lu Lt Lm Lo N Nd Nl No P Pc Pd Ps Pe Pi Pf Po S Sm Sc Sk So Z Zs Zl Zp M Mn Mc Me),
      do: no("\\p{#{name}}")

    {{:raw, "\\#{<<p>>}{#{name}}"}, r}
  end

  defp char([c | _], _) when c in ?0..?9 or c in ?a..?z or c in ?A..?Z, do: no("\\#{<<c>>}")
  defp char([c | r], _), do: {{:chr, c}, r}
  defp char([], _), do: no("a trailing backslash")

  defp hex(cs) do
    case Integer.parse(List.to_string(cs), 16) do
      {n, ""} -> n
      _ -> no("\\x#{List.to_string(cs)}")
    end
  end

  defp class([], _, _), do: no("an unclosed class")
  defp class([?] | r], _, items), do: {Enum.reverse(items), r}
  defp class([?[, c | _], _, _) when c in [?:, ?., ?=], do: no("a POSIX class [:...:]")

  defp class(r, st, items) do
    {a, r} = one(r, st)

    case {a, r} do
      {{:chr, a}, [?-, x | _] = r} when x != ?] ->
        case one(tl(r), st) do
          {{:chr, b}, r} when b >= a -> class(r, st, [{:range, a, b} | items])
          _ -> no("a range that ends in a class")
        end

      {a, r} ->
        class(r, st, [a | items])
    end
  end

  defp one([?\\, c | r], st) when c in ~c"dwsD", do: {{:raw, set(c, st)}, r}
  defp one([?\\, c | r], %{u: false} = st) when c in ~c"WS", do: {{:raw, set(c, st)}, r}

  defp one([?\\, c | _], _) when c in ~c"WS",
    do: no("\\#{<<c>>} inside a class with the option u")

  defp one([?\\, ?b | r], _), do: {{:chr, ?\b}, r}
  defp one([?\\ | r], st), do: char(r, st)
  defp one([c | r], _), do: {{:chr, c}, r}

  defp item({:raw, s}, _), do: s
  defp item({:chr, c}, st), do: both(c, st)

  defp item({:range, a, b}, %{i: true, u: false}) do
    folded =
      for c <- a..b, o = other(c), o != nil, o not in a..b, do: hex_of(o, false)

    [hex_of(a, false), "-", hex_of(b, false), folded]
  end

  defp item({:range, a, b}, st), do: [hex_of(a, st.u), "-", hex_of(b, st.u)]

  # caseless bytes: only ASCII letters fold, so both cases are spelled out instead of the flag i
  defp both(c, %{i: true, u: false}) do
    if o = other(c), do: [hex_of(c, false), hex_of(o, false)], else: hex_of(c, false)
  end

  defp both(c, st), do: hex_of(c, st.u)

  defp chr(c, %{i: true, u: false} = st),
    do: if(other(c), do: ["[", both(c, st), "]"], else: hex_of(c, false))

  defp chr(c, st), do: hex_of(c, st.u)

  defp other(c) when c in ?a..?z, do: c - 32
  defp other(c) when c in ?A..?Z, do: c + 32
  defp other(_), do: nil

  defp hex_of(c, _) when c in ?a..?z or c in ?A..?Z or c in ?0..?9, do: <<c>>

  defp hex_of(c, _) when c < 256,
    do: "\\x" <> String.pad_leading(Integer.to_string(c, 16), 2, "0")

  defp hex_of(c, true), do: "\\u{#{Integer.to_string(c, 16)}}"

  defp set(?d, %{u: true}), do: "\\p{Nd}"
  defp set(?d, _), do: "0-9"
  defp set(?w, %{u: true}), do: @word
  defp set(?w, _), do: "0-9A-Z_a-z"
  defp set(?s, %{u: true}), do: @space
  defp set(?s, _), do: "\\t-\\r\\x20"
  defp set(?D, %{u: true}), do: "\\P{Nd}"
  defp set(?D, _), do: "\\x00-\\x2f\\x3a-\\xff"
  defp set(?S, _), do: "\\x00-\\x08\\x0e-\\x1f\\x21-\\xff"
  defp set(?W, _), do: "\\x00-\\x2f\\x3a-\\x40\\x5b-\\x5e\\x60\\x7b-\\xff"
end
