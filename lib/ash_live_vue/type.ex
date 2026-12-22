defmodule AshLiveVue.Type do
  @moduledoc false
  # An Ash type as TypeScript, and its value as the page reads it.

  alias AshLiveVue.Act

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

  def ts({:array, type}, constraints) do
    items = constraints[:items] || []
    "Array<#{nullable(ts(type, items), constraints[:nil_items?] || false)}>"
  end

  def ts(type, constraints) do
    cond do
      type in @strings -> "string"
      type in [Ash.Type.Integer, Ash.Type.Float] -> "number"
      type == Ash.Type.Boolean -> "boolean"
      type == Ash.Type.Atom -> union(constraints[:one_of])
      type in [Ash.Type.Map, Ash.Type.Struct] -> map(constraints[:fields])
      enum?(type) -> union(type.values())
      new_type?(type) -> ts(Ash.Type.NewType.subtype_of(type), sub(type, constraints))
      true -> "unknown"
    end
  end

  def nullable(ts, true), do: ts <> " | null"
  def nullable(ts, _), do: ts

  defp union(nil), do: "string"
  defp union(values), do: Enum.map_join(values, " | ", &inspect(to_string(&1)))

  defp map(nil), do: "Record<string, unknown>"

  defp map(fields) do
    body =
      Enum.map_join(fields, "; ", fn {name, field} ->
        type = Ash.Type.get_type(field[:type])
        "#{Act.camel(name)}: #{type |> ts(field[:constraints] || []) |> nullable(nil?(field))}"
      end)

    "{ #{body} }"
  end

  def encode(nil, _type, _constraints), do: nil

  def encode(values, {:array, type}, constraints),
    do: Enum.map(values, &encode(&1, type, constraints[:items] || []))

  def encode(value, type, constraints) do
    cond do
      type in [Ash.Type.Map, Ash.Type.Struct] and constraints[:fields] != nil ->
        Map.new(constraints[:fields], fn {name, field} ->
          given = Map.get(value, name)

          if given == nil and not nil?(field),
            do: raise(ArgumentError, "the answer has no #{name}, which is allow_nil?: false")

          type = Ash.Type.get_type(field[:type])
          {Act.camel(name), encode(given, type, field[:constraints] || [])}
        end)

      not enum?(type) and new_type?(type) ->
        encode(value, Ash.Type.NewType.subtype_of(type), sub(type, constraints))

      is_boolean(value) or is_number(value) or (is_map(value) and not is_struct(value)) ->
        value

      type in [Ash.Type.Term, Ash.Type.Struct] ->
        value

      true ->
        to_string(value)
    end
  end

  defp nil?(field), do: Keyword.get(field, :allow_nil?, true)
  defp enum?(type), do: Spark.implements_behaviour?(type, Ash.Type.Enum)
  defp new_type?(type), do: Ash.Type.NewType.new_type?(type)
  defp sub(type, constraints), do: Ash.Type.NewType.constraints(type, constraints)
end
