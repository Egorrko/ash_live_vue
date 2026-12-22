defmodule BothSides.Ash do
  @moduledoc """
  The limits of an Ash action as data for a form: what is required, how long, which values.

      @browser true
      def connection_form, do: BothSides.Ash.form(Shop.Connection, :create)

  In the browser:

      import { check } from "@/both_sides/form"
      import { connectionForm } from "@/both_sides/forms"

      connectionForm.name.max_length           // 64
      check(connectionForm, { name: "" })      // { name: "required", ... }

  Read from the attributes and arguments the action accepts, their constraints, and the
  validations `present`, `match`, `string_length` and `one_of` that have no condition. All other
  validations stay on the server.
  """

  @compile {:no_warn_undefined, [Ash.Resource.Info, Ash.Type, Ash.Type.NewType]}

  def form(resource, action, only \\ nil) do
    action =
      Ash.Resource.Info.action(resource, action) ||
        raise ArgumentError, "no action #{inspect(action)} in #{inspect(resource)}"

    require = Map.get(action, :require_attributes) || []
    allow = Map.get(action, :allow_nil_input) || []

    accepted =
      for name <- Map.get(action, :accept) || [], do: Ash.Resource.Info.attribute(resource, name)

    inputs = for i <- accepted ++ action.arguments, i != nil, only == nil or i.name in only, do: i

    fields =
      Map.new(inputs, fn i ->
        required =
          (not i.allow_nil? and i.name not in allow and is_nil(Map.get(i, :default)) and
             action.type != :update) or i.name in require

        nullable = i.allow_nil? and i.name not in require

        {i.name,
         i.type |> field(i.constraints) |> Map.merge(%{required: required, nullable: nullable})}
      end)

    validations(resource, action) |> Enum.reduce(fields, &validation/2)
  end

  @doc false
  def field({:array, type}, constraints) do
    items =
      type
      |> field(constraints[:items] || [])
      |> Map.put(:nullable, constraints[:nil_items?] || false)

    %{type: :list, items: items} |> limits(constraints, [:min_length, :max_length])
  end

  def field(type, constraints) do
    cond do
      type in [Ash.Type.String, Ash.Type.CiString] ->
        %{
          type: :string,
          trim: Keyword.get(constraints, :trim?, true),
          allow_empty: Keyword.get(constraints, :allow_empty?, false),
          count: unit(constraints[:length_count])
        }
        |> limits(constraints, [:min_length, :max_length])
        |> match(constraints[:match])

      type == Ash.Type.Integer ->
        limits(%{type: :integer}, constraints, [:min, :max])

      type == Ash.Type.Float ->
        limits(%{type: :float}, constraints, [:min, :max, :greater_than, :less_than])

      type == Ash.Type.Boolean ->
        %{type: :boolean}

      type == Ash.Type.Atom and is_list(constraints[:one_of]) ->
        %{type: :one_of, one_of: constraints[:one_of]}

      Code.ensure_loaded?(type) and function_exported?(type, :values, 0) and
          function_exported?(type, :match, 1) ->
        %{type: :one_of, one_of: type.values()}

      Ash.Type.NewType.new_type?(type) ->
        field(Ash.Type.NewType.subtype_of(type), Ash.Type.NewType.constraints(type, constraints))

      true ->
        %{type: :any}
    end
  end

  # Ash counts the length in the unit the application chose
  defp unit(nil) do
    case Application.get_env(:ash, :default_string_length_count) do
      :codepoints -> :codepoints
      _ -> :graphemes
    end
  end

  defp unit(unit), do: unit

  defp limits(field, constraints, keys) do
    for key <- keys, value = number(constraints[key]), into: field, do: {key, value}
  end

  defp number(f) when is_function(f, 0), do: f.()
  defp number(n), do: n

  defp match(field, nil), do: field

  defp match(field, {Spark.Regex, :cache, [source, opts]}),
    do: match(field, Regex.compile!(source, opts))

  defp match(field, {m, f, a}), do: match(field, apply(m, f, a))

  defp match(field, %Regex{} = regex) do
    case BothSides.Regex.translate(regex.source, regex.opts) do
      {:ok, source, flags, mode} ->
        Map.update(field, :match, [[source, flags, mode]], &(&1 ++ [[source, flags, mode]]))

      # a check the browser would read differently is left to the server
      {:error, _} ->
        field
    end
  end

  defp validations(resource, action) do
    global = for v <- Ash.Resource.Info.validations(resource), action.type in v.on, do: v
    local = for %{validation: _} = v <- Map.get(action, :changes) || [], do: v
    for v <- global ++ local, v.where == [], v.validation != nil, do: v.validation
  end

  defp validation({Ash.Resource.Validation.Match, opts}, fields),
    do: change(fields, opts[:attribute], &match(&1, opts[:match]))

  defp validation({Ash.Resource.Validation.OneOf, opts}, fields),
    do: change(fields, opts[:attribute], &Map.put(&1, :one_of, opts[:values]))

  defp validation({Ash.Resource.Validation.StringLength, opts}, fields) do
    change(fields, opts[:attribute], fn
      %{count: count} = f when count != nil ->
        if count == unit(opts[:count]), do: string_length(f, opts), else: f

      f ->
        f
    end)
  end

  defp validation({Ash.Resource.Validation.Present, opts}, fields) do
    all? =
      opts[:exactly] == nil and opts[:at_most] == nil and
        opts[:at_least] in [nil, length(opts[:attributes])]

    if all?,
      do:
        Enum.reduce(opts[:attributes], fields, fn a, acc ->
          change(acc, a, &%{&1 | nullable: false})
        end),
      else: fields
  end

  defp validation(_, fields), do: fields

  defp string_length(field, opts) do
    field
    |> tighter(:min_length, opts[:exact] || opts[:min], &max/2)
    |> tighter(:max_length, opts[:exact] || opts[:max], &min/2)
  end

  defp change(fields, name, f),
    do: if(is_map_key(fields, name), do: Map.update!(fields, name, f), else: fields)

  defp tighter(field, _, nil, _), do: field
  defp tighter(field, key, n, pick), do: Map.update(field, key, n, &pick.(&1, n))
end
