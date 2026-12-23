defmodule AshLiveVue.Was do
  @moduledoc false
  # Two people have one record open. The page sends with each field what it was there (`was`: the
  # name -> the values it takes for its own, more than one while an answer is on its way), and the
  # UPDATE itself asks for it: read before and compared here, another could still come between.

  require Ash.Expr

  alias Ash.Resource.Attribute
  alias AshLiveVue.{Act, Mistake, Type, Value}

  @doc "The inputs of an act that can be compared: fields of the record, where the data layer keeps the condition."
  def fields(%{resource: resource} = act) do
    action = Act.action(act)
    arguments = Enum.map(action.arguments, & &1.name)

    if action.type == :update and action.manual == nil and
         Ash.DataLayer.data_layer_can?(resource, :changeset_filter),
       do:
         for(
           %Attribute{} = field <- Act.inputs(act),
           field.name not in arguments and Type.plain?(field.type, field.constraints),
           do: field
         ),
       else: []
  end

  @doc """
  `was` of the page as `[{field, values}]`: what each may hold for the update to go through. What it is
  being set to is among them: two who put the same do not disagree. An error is what to say in the
  log, `{title, opts}`.
  """
  def read(_act, nil, _input), do: {:ok, []}

  def read(act, was, input) when is_map(was) do
    fields = Map.new(fields(act), &{Act.camel(&1.name), &1})

    Enum.reduce_while(was, {:ok, []}, fn {key, values}, {:ok, read} ->
      field = fields[key]

      cond do
        field == nil ->
          {:halt,
           {:error,
            {"the page says what #{Mistake.given(key)} was, act #{inspect(act.name)} cannot compare it",
             note: "it compares #{Mistake.list(Map.keys(fields))}",
             help: "send it without `was`: an argument or a map is not compared with the record"}}}

        not is_map_key(input, field.name) ->
          {:halt,
           {:error,
            {"the page says what #{inspect(key)} was and does not send it to act #{inspect(act.name)}",
             []}}}

        casts = casts(field, values) ->
          {:cont, {:ok, [{field, casts ++ cast(field, input[field.name])} | read]}}

        true ->
          {:halt,
           {:error,
            {"what #{inspect(key)} was is no value of it, in act #{inspect(act.name)}",
             help: "the data of the screen gives it to the page as the action takes it"}}}
      end
    end)
  end

  def read(act, was, _input),
    do: {:error, {"`was` of act #{inspect(act.name)} is #{Mistake.kind(was)}, not a map", []}}

  defp casts(field, [_ | _] = values) do
    Enum.reduce_while(values, [], fn value, all ->
      case cast(field, value) do
        [] -> {:halt, nil}
        cast -> {:cont, cast ++ all}
      end
    end)
  end

  defp casts(_field, _values), do: nil

  # as it is, and as the constraints make it: the page has " A" that it sent, the database "A"
  defp cast(_field, blank) when blank in [nil, "", []], do: [nil]

  defp cast(%{type: type, constraints: constraints}, value) do
    with nil <- Value.wrong(value, type, constraints),
         {:ok, value} <- Ash.Type.cast_input(type, value, constraints) do
      case Ash.Type.apply_constraints(type, value, constraints) do
        {:ok, other} -> Enum.uniq([value, other])
        _ -> [value]
      end
    else
      _ -> []
    end
  end

  @doc """
  The update with the condition. A field that the person may not read is not compared: the answer
  would tell a guess from the value.
  """
  def guard(changeset, was) do
    for {field, values} <- was, not hidden?(changeset.data, field), reduce: changeset do
      guarded ->
        # what a change of the action made of the input: a name in small letters
        set = for {:ok, value} <- [Map.fetch(changeset.attributes, field.name)], do: value
        Ash.Changeset.filter(guarded, holds(field, Enum.uniq(values ++ set)))
    end
  end

  defp hidden?(record, field), do: is_struct(Map.get(record, field.name), Ash.ForbiddenField)

  defp holds(field, values) do
    values
    |> Enum.map(&equal(field, &1))
    |> Enum.reduce(fn one, other -> Ash.Expr.expr(^one or ^other) end)
  end

  # a loader that writes `text || ""` shows both as one: the person saw an empty field
  defp equal(%{name: name} = field, nil) do
    case Type.empty(field.type) do
      nil -> Ash.Expr.expr(is_nil(^Ash.Expr.ref(name)))
      empty -> Ash.Expr.expr(is_nil(^Ash.Expr.ref(name)) or ^Ash.Expr.ref(name) == ^empty)
    end
  end

  defp equal(%{name: name}, value), do: Ash.Expr.expr(^Ash.Expr.ref(name) == ^value)

  @doc "Whether the change found no row: its condition did not hold, or the record is gone."
  def stale?(%Ash.Error.Changes.StaleRecord{}), do: true
  def stale?(%{errors: errors}) when is_list(errors), do: Enum.any?(errors, &stale?/1)
  def stale?(_error), do: false

  @doc "The first field that somebody else has changed; nil: it was changed back meanwhile."
  def changed(record, was),
    do: Enum.find_value(was, fn {f, values} -> if differs?(record, f, values), do: f.name end)

  defp differs?(record, field, values) do
    now = Map.get(record, field.name)
    now = if now in ["", []], do: nil, else: now

    not hidden?(record, field) and
      not Enum.any?(values, fn value ->
        value == now or (value != nil and now != nil and Ash.Type.equal?(field.type, value, now))
      end)
  end
end
