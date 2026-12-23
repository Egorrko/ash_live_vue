defmodule AshLiveVue.Type do
  @moduledoc false
  # An Ash type as TypeScript, and its value as the page reads it.
  #
  # An embedded resource and a union are documents: they are declared once, by name, in types.ts
  # (`AshLiveVue.Types`). Here such a type is only a mark, `ref/2`, which gets its name there.
  # A document goes into Ash as the page sent it, so inside of it the keys stay as declared.

  alias AshLiveVue.{Act, Check}
  alias Ash.Resource.Info

  @strings [
    Ash.Type.String,
    Ash.Type.CiString,
    Ash.Type.UUID,
    Ash.Type.UUIDv7,
    Ash.Type.Date,
    Ash.Type.DateTime,
    Ash.Type.UtcDatetime,
    Ash.Type.UtcDatetimeUsec,
    Ash.Type.NaiveDatetime,
    Ash.Type.Time,
    Ash.Type.Decimal
  ]

  @doc """
  The type in TypeScript, with marks for the types that have a name. `:side` is what the page sends
  (`:in`) or gets (`:out`); `:document`, whether it is a part of a document; `:given`, the modules
  whose type the page has written itself.
  """
  def ts(type, constraints, opts \\ [])

  def ts({:array, type}, constraints, opts) do
    items = constraints[:items] || []
    "Array<#{type |> ts(items, opts) |> nullable(constraints[:nil_items?] || false)}>"
  end

  def ts(type, constraints, opts) do
    cond do
      type in (opts[:given] || []) -> ref(type, opts[:side])
      type in @strings -> "string"
      type in [Ash.Type.Integer, Ash.Type.Float] -> "number"
      type == Ash.Type.Boolean -> "boolean"
      type == Ash.Type.Atom -> one_of(constraints[:one_of])
      type in [Ash.Type.Map, Ash.Type.Struct] -> map(constraints[:fields], opts)
      type == Ash.Type.Union -> union(constraints[:types], opts)
      embedded?(type) -> ref(type, opts[:side])
      enum?(type) -> if opts[:document], do: ref(type, opts[:side]), else: one_of(type.values())
      new_type?(type) -> new_type(type, constraints, opts)
      true -> "unknown"
    end
  end

  @doc "A value that is compared as a whole, in the page and in the database: no map, no record."
  def plain?({:array, type}, constraints), do: plain?(type, constraints[:items] || [])

  def plain?(type, constraints) do
    cond do
      type in @strings or type in [Ash.Type.Integer, Ash.Type.Float] -> true
      type in [Ash.Type.Boolean, Ash.Type.Atom] or enum?(type) -> true
      new_type?(type) -> plain?(Ash.Type.NewType.subtype_of(type), sub(type, constraints))
      true -> false
    end
  end

  @doc "What a page shows as it shows nil; nil: the type has no such value."
  def empty({:array, _type}), do: []
  def empty(type) when type in [Ash.Type.String, Ash.Type.CiString], do: ""

  def empty(type),
    do:
      if(not enum?(type) and new_type?(type),
        do: type |> Ash.Type.NewType.subtype_of() |> empty()
      )

  def nullable(ts, true), do: ts <> " | null"
  def nullable(ts, _), do: ts

  @doc "What a named type is, the text after `export type Name =`."
  def declaration(module, opts) do
    opts = Keyword.put(opts, :document, true)

    cond do
      embedded?(module) -> "{\n#{module |> fields(opts) |> Enum.map_join("\n", &("  " <> &1))}\n}"
      enum?(module) -> one_of(module.values())
      true -> ts(Ash.Type.NewType.subtype_of(module), own(module), opts)
    end
  end

  @doc "Whether the type may have a declaration of its own."
  def named?(module), do: embedded?(module) or enum?(module) or named_new_type?(module)

  @mark ~r/<<(in|out):([\w.]+)>>/
  defp ref(module, side), do: "<<#{side || :out}:#{module}>>"

  @doc "The modules that the text names."
  def refs(text) do
    for [_, _side, module] <- Regex.scan(@mark, text),
        uniq: true,
        do: String.to_existing_atom(module)
  end

  @doc "The text with `name.(module, side)` in place of each mark."
  def resolve(text, name) do
    Regex.replace(@mark, text, fn _, side, module ->
      name.(String.to_existing_atom(module), String.to_existing_atom(side))
    end)
  end

  @doc "The limits of a named type by field, as `BothSides.Ash` reads them; nil when it has none."
  def limits(module) do
    cond do
      embedded?(module) ->
        form = if action = create(module), do: BothSides.Ash.form(module, action.name), else: %{}

        for i <- inputs(module),
            limit =
              limit(form[i.name] || BothSides.Ash.field(i.type, i.constraints), i.constraints),
            do: {i.name, limit}

      enum?(module) or Ash.Type.NewType.subtype_of(module) == Ash.Type.Atom ->
        module
        |> BothSides.Ash.field(own(module))
        |> limit([])
        |> List.wrap()
        |> Enum.flat_map(& &1)

      true ->
        for {name, field} <- own(module)[:fields] || [],
            type = Ash.Type.get_type(field[:type]),
            constraints = field[:constraints] || [],
            limit = limit(BothSides.Ash.field(type, constraints), constraints),
            do: {name, limit}
    end
    |> case do
      [] -> nil
      limits -> limits
    end
  end

  @limits [:min, :max, :greater_than, :less_than, :min_length, :max_length, :one_of]

  # a type with its own cast: of its constraints, those that say the same everywhere
  defp limit(%{type: :any}, constraints) do
    limits = for {key, n} <- constraints, key in @limits, is_number(n), into: %{}, do: {key, n}
    if limits != %{}, do: limits
  end

  defp limit(field, constraints) do
    items = if field[:items], do: limit(field.items, constraints[:items] || [])
    limits = field |> Map.take(@limits) |> Map.merge(if items, do: %{items: items}, else: %{})
    if limits != %{}, do: limits
  end

  defp one_of(nil), do: "string"
  defp one_of(values), do: Enum.map_join(values, " | ", &inspect(to_string(&1)))

  defp map(nil, _opts), do: "Record<string, unknown>"

  defp map(fields, opts) do
    body =
      Enum.map_join(fields, "; ", fn {name, field} ->
        ts = field[:type] |> Ash.Type.get_type() |> ts(field[:constraints] || [], opts)
        # Ash takes a map without the key as one with nil in it
        optional = if opts[:side] == :in and nil?(field), do: "?", else: ""
        "#{key(name, opts)}#{optional}: #{nullable(ts, nil?(field))}"
      end)

    "{ #{body} }"
  end

  # the keys of a map that is sent are not translated on the way to Ash, those of an answer are
  defp key(name, opts),
    do: if(opts[:document] || opts[:side] == :in, do: name, else: Act.camel(name))

  defp union(types, opts) do
    opts = Keyword.put(opts, :document, true)

    types
    |> Enum.map(fn {_name, member} -> member(member, opts) end)
    |> Enum.uniq()
    |> Enum.join(" | ")
  end

  # the tag is always sent, also when the member has a default for it
  defp member(member, opts) do
    ts = ts(member[:type], member[:constraints] || [], opts)
    tag = member[:tag]

    cond do
      tag == nil -> ts
      member[:tag_value] == nil -> "{ #{tag}?: null } & #{group(ts)}"
      tagged?(member, opts) -> ts
      true -> "{ #{tag}: #{literal(member[:tag_value])} } & #{group(ts)}"
    end
  end

  # the member itself says which one it is
  defp tagged?(member, opts) do
    embedded?(member[:type]) and member[:type] not in (opts[:given] || []) and
      "#{member[:tag]}: #{literal(member[:tag_value])}" in fields(member[:type], opts)
  end

  defp group(ts), do: if(String.contains?(ts, " | "), do: "(#{ts})", else: ts)
  defp literal(value), do: Jason.encode!(value)

  defp fields(module, opts) do
    if opts[:side] == :in do
      action = create(module)

      for i <- inputs(module) do
        required =
          if action, do: Check.required?(action, i), else: not i.allow_nil? and i.default == nil

        "#{i.name}#{if required, do: "", else: "?"}: #{field(i, opts)}"
      end
    else
      for a <- Info.public_attributes(module), do: "#{a.name}: #{field(a, opts)}"
    end
  end

  defp field(i, opts), do: i.type |> ts(i.constraints, opts) |> nullable(i.allow_nil?)

  # Ash makes an embedded resource by its primary create
  defp create(module), do: Info.primary_action(module, :create)

  defp inputs(module) do
    if action = create(module),
      do: Act.inputs(%{resource: module, action: action.name, opts: []}),
      else: Enum.filter(Info.public_attributes(module), & &1.writable?)
  end

  # by name inside a document, unless the place narrows it with constraints of its own
  defp new_type(type, constraints, opts) do
    subtype = Ash.Type.NewType.subtype_of(type)
    # none in a place with `init?: false`, which a type that leads to itself needs
    here = if constraints == [], do: own(type), else: sub(type, constraints)
    text = &ts(subtype, &1, opts)

    if (opts[:document] || subtype == Ash.Type.Union) and named_new_type?(type) and
         (constraints == [] or text.(here) == text.(own(type))),
       do: ref(type, opts[:side]),
       else: text.(here)
  end

  defp named_new_type?(type) do
    new_type?(type) and
      case Ash.Type.NewType.subtype_of(type) do
        Ash.Type.Union -> true
        Ash.Type.Atom -> own(type)[:one_of] != nil
        map when map in [Ash.Type.Map, Ash.Type.Struct] -> own(type)[:fields] != nil
        _ -> false
      end
  end

  # the constraints of the type itself, without those of a place that uses it
  defp own(type) do
    {:ok, constraints} = Ash.Type.init(type, [])
    if new_type?(type), do: Ash.Type.NewType.constraints(type, constraints), else: constraints
  end

  def encode(value, type, constraints, key \\ &Act.camel/1)

  def encode(nil, _type, _constraints, _key), do: nil

  def encode(values, {:array, type}, constraints, key),
    do: Enum.map(values, &encode(&1, type, constraints[:items] || [], key))

  def encode(%Ash.Union{type: name, value: value}, type, constraints, _key) do
    member = sub(type, constraints)[:types][name]
    encoded = encode(value, member[:type], member[:constraints] || [], &to_string/1)

    # a member that does not keep its tag
    if is_map(encoded) and member[:tag] != nil and member[:tag_value] != nil and
         not is_map_key(encoded, member[:tag]),
       do: Map.put_new(encoded, to_string(member[:tag]), member[:tag_value]),
       else: encoded
  end

  def encode(value, type, constraints, key) do
    cond do
      type in [Ash.Type.Map, Ash.Type.Struct] and constraints[:fields] != nil ->
        Map.new(constraints[:fields], fn {name, field} ->
          given = given!(value, name, nil?(field))
          type = Ash.Type.get_type(field[:type])
          {key.(name), encode(given, type, field[:constraints] || [], key)}
        end)

      is_struct(value) and embedded?(type) ->
        Map.new(Info.public_attributes(type), fn a ->
          given = given!(value, a.name, a.allow_nil?)
          {to_string(a.name), encode(given, a.type, a.constraints, &to_string/1)}
        end)

      not enum?(type) and new_type?(type) ->
        encode(value, Ash.Type.NewType.subtype_of(type), sub(type, constraints), key)

      is_boolean(value) or is_number(value) or (is_map(value) and not is_struct(value)) ->
        value

      type in [Ash.Type.Term, Ash.Type.Struct] ->
        value

      true ->
        to_string(value)
    end
  end

  defp given!(value, name, nil?) do
    given = Map.get(value, name)

    if given == nil and not nil?,
      do: raise(ArgumentError, "the answer has no #{name}, which is allow_nil?: false")

    given
  end

  defp nil?(field), do: Keyword.get(field, :allow_nil?, true)
  defp enum?(type), do: Spark.implements_behaviour?(type, Ash.Type.Enum)
  defp new_type?(type), do: Ash.Type.NewType.new_type?(type)
  defp sub(type, constraints), do: Ash.Type.NewType.constraints(type, constraints)

  defp embedded?(type),
    do: Code.ensure_loaded?(type) and Info.resource?(type) and Info.embedded?(type)
end
