defmodule BothSides.Types do
  @moduledoc false
  # `@spec` -> what the generated files need: a TypeScript type and a codec that turns a plain
  # JS value into the term the Elixir function expects.

  @doc "`{[{ts, codec}], ts_of_result, named_types}` of a function, or throws `{:type, reason}`."
  def spec(module, name, arity) do
    {:ok, specs} = Code.Typespec.fetch_specs(module)

    case List.keyfind(specs, {name, arity}, 0) do
      {_, [form]} ->
        {args, out} = signature(form)
        Process.put(:both_sides_named, %{})
        args = Enum.map(args, &type(&1, module))
        out = type(out, module)
        {args, out, Process.delete(:both_sides_named)}

      {_, _several} ->
        throw({:type, "has several @spec clauses; write one"})

      nil ->
        throw({:type, "has no @spec; the TypeScript types are read from it"})
    end
  end

  defp signature({:type, _, :fun, [{:type, _, :product, args}, out]}), do: {args, out}

  defp signature({:type, _, :bounded_fun, _}),
    do: throw({:type, "has a @spec with `when`; name the types with @type"})

  # Every clause returns {ts, codec}. Codecs are JSON: see priv/codec.js.
  defp type({:ann_type, _, [_, t]}, m), do: type(t, m)
  defp type({:paren_type, _, [t]}, m), do: type(t, m)
  defp type({:atom, _, nil}, _), do: {"null", "null"}
  defp type({:atom, _, b}, _) when is_boolean(b), do: {to_string(b), ["is", b]}
  defp type({:atom, _, a}, _), do: {json(a), ["atom", a]}
  defp type({:integer, _, n}, _), do: {to_string(n), ["is", n]}
  defp type({:op, _, :-, {:integer, _, n}}, _), do: {"-#{n}", ["is", -n]}

  defp type({:type, _, t, []}, _)
       when t in [:integer, :non_neg_integer, :pos_integer, :neg_integer],
       do: {"number", to_string(t)}

  defp type({:type, _, t, []}, _) when t in [:byte, :char, :arity], do: {"number", "integer"}

  defp type({:type, _, :range, [a, b]}, _), do: {"number", ["range", int(a), int(b)]}
  defp type({:type, _, :float, []}, _), do: {"number", "float"}
  defp type({:type, _, :number, []}, _), do: {"number", "number"}
  defp type({:type, _, :boolean, []}, _), do: {"boolean", "boolean"}
  defp type({:type, _, :binary, _}, _), do: {"string", "string"}
  defp type({:type, _, :atom, []}, _), do: {"string", "atom"}
  defp type({:type, _, t, []}, _) when t in [:any, :term], do: {"unknown", "json"}
  defp type({:type, _, :map, :any}, _), do: {"Record<string, unknown>", "json"}
  defp type({:type, _, nil, []}, _), do: {"never[]", ["list", "json"]}

  defp type({:type, _, :union, members}, m) do
    members = members |> Enum.map(&type(&1, m)) |> Enum.uniq()

    {Enum.map_join(members, " | ", &elem(&1, 0)), ["union" | Enum.map(members, &elem(&1, 1))]}
  end

  defp type({:type, _, l, [t]}, m) when l in [:list, :nonempty_list] do
    {ts, codec} = type(t, m)
    {"Array<#{ts}>", ["list", codec]}
  end

  defp type({:type, _, :tuple, ts}, m) when is_list(ts) do
    ts = Enum.map(ts, &type(&1, m))
    {"[#{Enum.map_join(ts, ", ", &elem(&1, 0))}]", ["tuple" | Enum.map(ts, &elem(&1, 1))]}
  end

  defp type({:type, _, :map, []}, _), do: {"Record<string, never>", ["map", nil, []]}

  defp type({:type, _, :map, fields}, m) do
    case Enum.find(fields, &match?({_, _, _, [{:atom, _, :__struct__}, _]}, &1)) do
      {_, _, _, [_, {:atom, _, struct}]} -> struct(struct, fields, m)
      nil -> map(nil, fields, m)
    end
  end

  defp type({:user_type, _, name, args}, m), do: named(m, name, args)

  defp type({:remote_type, _, [{:atom, _, String}, {:atom, _, :t}, []]}, _),
    do: {"string", "string"}

  defp type({:remote_type, _, [{:atom, _, Date}, {:atom, _, :t}, []]}, _), do: {"string", "date"}

  defp type({:remote_type, _, [{:atom, _, mod}, {:atom, _, name}, args]}, _),
    do: named(mod, name, args)

  defp type(other, _) do
    {:"::", _, [_, quoted]} = Code.Typespec.type_to_quoted({:t, other, []})

    throw(
      {:type, "uses the type #{Macro.to_string(quoted)}, which has no TypeScript counterpart"}
    )
  end

  defp struct(struct, fields, m) do
    fields = Enum.reject(fields, &match?({_, _, _, [{:atom, _, :__struct__}, _]}, &1))
    map(struct, fields, m)
  end

  defp map(struct, fields, m) do
    {keyed, open} = Enum.split_with(fields, &match?({_, _, _, [{:atom, _, _}, _]}, &1))

    case {keyed, open} do
      {keyed, []} ->
        fields =
          for {_, _, kind, [{:atom, _, key}, t]} <- keyed do
            {ts, codec} = type(t, m)
            {key, kind == :map_field_exact, ts, codec}
          end

        ts =
          Enum.map_join(fields, "; ", fn {key, required, ts, _} ->
            "#{key(key)}#{if !required, do: "?"}: #{ts}"
          end)

        {"{ #{ts} }",
         [
           "map",
           struct,
           Enum.map(fields, fn {key, required, _, codec} -> [key, required, codec] end)
         ]}

      {[], [{_, _, _, [k, v]}]} ->
        {key_ts, key} = type(k, m)
        {ts, codec} = type(v, m)

        if key_ts == "string" or String.starts_with?(key_ts, "\""),
          do: {"Partial<Record<#{key_ts}, #{ts}>>", ["record", key, codec]},
          else: throw({:type, "uses a map with #{key_ts} keys; JS objects have string keys only"})

      _ ->
        throw({:type, "uses a map that mixes named keys with a key type"})
    end
  end

  defp named(m, name, args) do
    seen = Process.get(:both_sides_named)
    ts_name = name |> to_string() |> Macro.camelize()
    ts_name = if name == :t, do: m |> Module.split() |> List.last(), else: ts_name

    case seen do
      %{^ts_name => {{^m, ^name}, :open}} ->
        throw({:type, "uses the recursive type #{name}()"})

      %{^ts_name => {{^m, ^name}, codec, _}} when args == [] ->
        {ts_name, codec}

      _ ->
        with [] <- args,
             {:ok, types} <- Code.Typespec.fetch_types(m),
             {_, {_, form, []}} <-
               Enum.find(types, fn {_, {n, _, a}} -> n == name and a == [] end) do
          ts_name =
            if Map.has_key?(seen, ts_name), do: ts_name <> "#{map_size(seen)}", else: ts_name

          Process.put(:both_sides_named, Map.put(seen, ts_name, {{m, name}, :open}))
          {ts, codec} = type(form, m)

          Process.put(
            :both_sides_named,
            Map.put(Process.get(:both_sides_named), ts_name, {{m, name}, codec, ts})
          )

          {ts_name, codec}
        else
          _ ->
            throw(
              {:type, "uses the type #{inspect(m)}.#{name}/#{length(args)}, which cannot be read"}
            )
        end
    end
  end

  defp int({:integer, _, n}), do: n
  defp int({:op, _, :-, {:integer, _, n}}), do: -n
  defp key(k), do: if(to_string(k) =~ ~r/^[a-zA-Z_$][\w$]*$/, do: to_string(k), else: json(k))
  defp json(v), do: JSON.encode!(v)
end
