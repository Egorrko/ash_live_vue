defmodule AshLiveVue.Types do
  @moduledoc false
  # The types that have a name, `<out>/types.ts`: each embedded resource, union, enum and typed map
  # that the acts of the screens reach or `types:` of mix.exs lists, declared once.

  alias AshLiveVue.{Gen, Mistake, Type}

  # what TypeScript or the generated text itself calls so
  @taken ~w(Array Record Map Set Date Partial Pick Omit Readonly)

  defstruct names: %{}, given: %{}, two: MapSet.new()

  @doc """
  Names what the `texts` (of `AshLiveVue.Type`) and the entries of `types:` lead to. `taken`: the names the
  clients import from elsewhere.
  """
  def new(texts, entries \\ [], taken \\ []) do
    given = given(entries)
    chosen = for {module, name} <- entries, is_binary(name), into: %{}, do: {module, name}
    listed = for e <- entries, m = module(e), not is_map_key(given, m), do: m

    all = reach(listed ++ Enum.flat_map(texts, &Type.refs/1), given, [])
    hand = for {_, {:ts, type, _}} <- given, name <- Gen.names(type), do: name
    names = names(all, chosen, MapSet.new(@taken ++ taken ++ hand))
    two(%__MODULE__{names: names, given: given})
  end

  @doc "The modules whose type the page has written itself."
  def given(entries), do: for({module, {:ts, _, _} = ts} <- entries, into: %{}, do: {module, ts})

  @doc "What is wrong with `types:`."
  def mistakes(entries) do
    for entry <- entries, title = wrong(entry) do
      Mistake.new({"mix.exs", 1}, "`types:` of ash_live_vue #{title}",
        word: if(is_atom(module(entry)), do: inspect(module(entry))),
        help: [
          "MyApp.Query: an embedded resource, a union, an enum or a map with fields",
          "{MyApp.Query, \"Question\"}: the same under another name",
          "{MyApp.Text, {:ts, \"Text\", \"@/lib/text\"}}: a type the page has written itself"
        ]
      )
    end
  end

  defp wrong({module, {:ts, type, from}})
       when is_atom(module) and is_binary(type) and is_binary(from),
       do:
         if(not Code.ensure_loaded?(module),
           do: "names #{inspect(module)}, there is no such module"
         )

  defp wrong({module, name}) when is_atom(module) and is_binary(name) do
    if name =~ ~r/^[A-Z]\w*$/,
      do: wrong(module),
      else: "calls #{inspect(module)} #{inspect(name)}, which is no name of a type"
  end

  defp wrong(module) when is_atom(module) do
    cond do
      not Code.ensure_loaded?(module) -> "names #{inspect(module)}, there is no such module"
      not Type.named?(module) -> "names #{inspect(module)}, which is no type to declare"
      true -> nil
    end
  end

  defp wrong(other), do: "has #{inspect(other)}, which is no type"

  defp module({module, _}), do: module
  defp module(module), do: module

  @doc "The text with the names in place of the marks."
  def resolve(text, types), do: Type.resolve(text, &name(types, &1, &2))

  @doc "What a file with this text imports: the types of the page and, for a client, those of types.ts."
  def imports(text, types) do
    for module <- Type.refs(text), do: Map.get(types.given, module) || own(text, module, types)
  end

  defp own(text, module, types) do
    names =
      for side <- [:in, :out], text =~ "<<#{side}:#{module}>>", do: name(types, module, side)

    {:ts, names |> Enum.uniq() |> Enum.join(" "), "./types"}
  end

  @doc "The text of types.ts, nil when nothing has a name."
  def file(%{names: names}) when names == %{}, do: nil

  def file(types) do
    all = Enum.sort_by(types.names, &elem(&1, 1))
    texts = for {module, _} <- all, side <- [:in, :out], do: text(module, side, types)

    imports =
      texts |> Enum.join() |> imports(types) |> Enum.reject(&match?({_, _, "./types"}, &1))

    """
    // The embedded resources, unions and enums of the application: `X` is what the page gets,
    // `XInput` what it may send, `xLimits` what the server allows.
    #{Gen.imports(imports)}
    #{Enum.map_join(all, "\n", fn {module, name} -> declare(module, name, types) end)}\
    """
  end

  defp declare(module, name, types) do
    out = "export type #{name} = #{module |> text(:out, types) |> resolve(types)}\n"

    input =
      if module in types.two,
        do: "export type #{name}Input = #{module |> text(:in, types) |> resolve(types)}\n"

    limits =
      if limits = Type.limits(module) do
        lines = Enum.map_join(limits, "\n", fn {k, v} -> "  #{k}: #{Gen.json(v)}," end)
        "export const #{first_down(name)}Limits = {\n#{lines}\n} as const\n"
      end

    "#{out}#{input}#{limits}"
  end

  defp first_down(<<first::binary-size(1), rest::binary>>), do: String.downcase(first) <> rest

  defp text(module, side, %{given: given}),
    do: Type.declaration(module, side: side, given: Map.keys(given))

  # a type may lead to itself
  defp reach([], _given, seen), do: seen

  defp reach([module | rest], given, seen) do
    if module in seen or is_map_key(given, module) do
      reach(rest, given, seen)
    else
      types = %{given: given}
      next = for side <- [:in, :out], m <- module |> text(side, types) |> Type.refs(), do: m
      reach(next ++ rest, given, [module | seen])
    end
  end

  # the last word of the module; more of its words for all that would be called the same
  defp names(modules, chosen, taken, words \\ %{}) do
    name = fn m ->
      chosen[m] || m |> Module.split() |> Enum.take(-(words[m] || 1)) |> Enum.join()
    end

    names = Map.new(modules, &{&1, name.(&1)})
    claims = Enum.frequencies(for {_, n} <- names, name <- [n, n <> "Input"], do: name)

    same =
      for {m, n} <- names,
          claims[n] > 1 or claims[n <> "Input"] > 1 or n in taken or (n <> "Input") in taken,
          do: m

    longer = for m <- same, chosen[m] == nil, (words[m] || 1) < length(Module.split(m)), do: m

    cond do
      same == [] ->
        names

      longer == [] ->
        raise ArgumentError,
              "types with one name, #{names[hd(same)]}: #{Mistake.list(same)}; name them in `types:` of ash_live_vue in mix.exs"

      true ->
        names(
          modules,
          chosen,
          taken,
          Enum.reduce(longer, words, &Map.update(&2, &1, 2, fn n -> n + 1 end))
        )
    end
  end

  # the types that are not the same sent and got: by themselves, or because of what is in them
  defp two(types) do
    more =
      for {module, _} <- types.names,
          module |> text(:in, types) |> resolve(types) !=
            module |> text(:out, types) |> resolve(types),
          into: MapSet.new(),
          do: module

    if MapSet.equal?(more, types.two), do: types, else: two(%{types | two: more})
  end

  defp name(types, module, side) do
    case types.given do
      %{^module => {:ts, type, _}} ->
        if type =~ " ", do: "(#{type})", else: type

      _ ->
        types.names[module] <> if(side == :in and module in types.two, do: "Input", else: "")
    end
  end
end
