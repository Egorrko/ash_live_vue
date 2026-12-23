defmodule AshLiveVue.Fuzz.Records do
  @moduledoc false
  # Which records are on the screen: the ids among its assigns, told apart by asking each resource
  # which of them are its own. `seen` is what `seen/2` found.

  @uuid ~r/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i
  @not_shown [:__changed__, :flash, :uploads, :streams, :live_action, :myself]

  @doc "`%{ids: _, texts: _}` of the assigns, in the order of the screen: a seed makes the same choice."
  def seen(screen, assigns) do
    data = List.flatten(screen.__ash_screen__().data)
    rest = assigns |> Map.drop(@not_shown ++ data) |> Enum.sort_by(&elem(&1, 0))
    found = for(name <- data, do: {name, assigns[name]}) ++ rest
    {ids, texts} = found |> Enum.flat_map(fn {key, value} -> walk(key, value) end) |> split()
    %{ids: ids, texts: texts}
  end

  defp split(found) do
    {ids, texts} = found |> Enum.uniq() |> Enum.split_with(&match?({:id, _}, &1))
    {Enum.map(ids, &elem(&1, 1)), Enum.map(texts, &elem(&1, 1))}
  end

  # of a record only which one it is: the page is given maps
  defp walk(_key, %_{} = struct), do: walk(:id, Map.get(struct, :id))

  defp walk(_key, map) when is_map(map),
    do:
      map |> Enum.sort_by(&elem(&1, 0)) |> Enum.flat_map(fn {key, value} -> walk(key, value) end)

  defp walk(key, list) when is_list(list), do: Enum.flat_map(list, &walk(key, &1))

  defp walk(key, text) when is_binary(text) do
    cond do
      text =~ @uuid or id?(key) -> [{:id, text}]
      byte_size(text) <= 200 and String.printable?(text) -> [{:text, text}]
      true -> []
    end
  end

  defp walk(key, number) when is_integer(number), do: if(id?(key), do: [{:id, number}], else: [])
  defp walk(_key, _value), do: []

  defp id?(key) when is_atom(key) or is_binary(key),
    do: to_string(key) =~ ~r/(^id|_ids?|I[dD]s?)$/

  defp id?(_key), do: false

  @doc "The resource whose id the input is: of the relation that has it, or the one named so."
  def resource(act, input) do
    name = to_string(input)

    if name =~ ~r/_ids?$/ do
      relation =
        act.resource
        |> Ash.Resource.Info.relationships()
        |> Enum.find(&(&1.type == :belongs_to and &1.source_attribute == input))

      if relation,
        do: relation.destination,
        else: named(act, String.replace(name, ~r/_ids?$/, ""))
    end
  end

  defp named(%{resource: resource}, name) do
    domain = Ash.Resource.Info.domain(resource)

    if domain,
      do:
        domain
        |> Ash.Domain.Info.resources()
        |> Enum.find(&(&1 |> Module.split() |> List.last() |> Macro.underscore() == name))
  end

  @doc "The ids on the screen that are of this resource; all of them when it cannot be asked."
  def on_screen(resource, %{ids: ids}) do
    case own(resource, ids) do
      {:ok, own} -> Enum.filter(ids, &(to_string(&1) in own))
      :unknown -> ids
    end
  end

  @doc "Ids that an act should refuse: `{what is wrong, id}`."
  def wrong(resource, %{ids: ids} = seen) do
    own = on_screen(resource, seen)
    other = for id <- ids -- own, do: {"an id of something else", id}
    hidden = for id <- hidden(resource, own), do: {"a record that is not on the screen", id}
    junk = for v <- ["", "fuzz", nil, -1, %{"id" => 1}, []], do: {"not an id", v}

    # one of each kind, whatever their number
    for [_ | _] = some <- [other, hidden, junk, [{"gone", gone(resource)}]], do: Enum.random(some)
  end

  @doc "An id of the right type that nothing has."
  def gone(resource) do
    if key(resource) |> integer?(), do: 2_000_000_000 + :rand.uniform(1_000), else: uuid()
  end

  defp integer?(nil), do: false
  defp integer?(key), do: Ash.Type.storage_type(key.type, key.constraints) in [:integer, :bigint]

  def uuid do
    <<a::48, _::4, b::12, _::2, c::62>> = :rand.bytes(16)
    Ecto.UUID.load!(<<a::48, 4::4, b::12, 2::2, c::62>>)
  end

  defp key(resource) do
    case Ash.Resource.Info.primary_key(resource) do
      [name] -> Ash.Resource.Info.attribute(resource, name)
      _ -> nil
    end
  end

  defp own(_resource, []), do: {:ok, []}

  defp own(resource, ids) do
    with %{} = key <- key(resource) do
      typed =
        for id <- ids,
            {:ok, id} when id != nil <- [Ash.Type.cast_input(key.type, id, key.constraints)],
            do: id

      read(resource, key, &Ash.Query.do_filter(&1, [{key.name, [in: typed]}]))
    else
      nil -> :unknown
    end
  end

  defp hidden(resource, own) do
    with %{} = key <- key(resource),
         {:ok, found} <- read(resource, key, &Ash.Query.limit(&1, 20 + length(own))),
         do: found -- Enum.map(own, &to_string/1),
         else: (_ -> [])
  end

  # with no rights asked: whether the person may is for the act to say
  defp read(resource, key, narrow) do
    query = resource |> Ash.Query.new() |> Ash.Query.select([key.name]) |> narrow.()

    case Ash.read(query, authorize?: false) do
      {:ok, records} when is_list(records) ->
        {:ok, Enum.map(records, &to_string(Map.get(&1, key.name)))}

      _ ->
        :unknown
    end
  rescue
    _ -> :unknown
  end
end
