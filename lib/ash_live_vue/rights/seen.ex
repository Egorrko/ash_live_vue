defmodule AshLiveVue.Rights.Seen do
  @moduledoc false
  # What a page was given: which of the records that the test has named are in the props of its Vue
  # components, and with which fields. A record is known by its id, or by a text that only it has:
  # a page may show a title and no id.

  alias AshLiveVue.Act

  @compile {:no_warn_undefined, [LazyHTML, LiveVue.Test]}

  @uuid ~r/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i
  # the id of another record beside this one, not the record itself
  @reference ~r/(^id|\.id|_ids?|I[dD]s?)$/
  # a map by id, by number or by day: its keys are no names of fields
  @counted ~r/^\d[\d\-:.TZ]*$/
  # shorter ones are the same by chance
  @text 4

  ## the records of the test

  @doc "The records of the test: names -> records of Ash, or a text that says what is wrong."
  def known(records) do
    case for {name, value} <- records, not record?(value), do: name do
      [] -> {:ok, records |> Enum.map(&one/1) |> own_texts()}
      wrong -> {:error, "records: takes records of Ash, #{Enum.join(wrong, ", ")} is none"}
    end
  end

  defp record?(%resource{}), do: Ash.Resource.Info.resource?(resource)
  defp record?(_value), do: false

  defp one({name, %resource{} = record}) do
    id =
      case Ash.Resource.Info.primary_key(resource) do
        [key] -> to_string(Map.get(record, key))
        _several -> nil
      end

    %{name: name, resource: resource, id: id, param: param(record, id), texts: texts(record)}
  end

  # as ~p writes it into an address
  defp param(record, id) do
    Phoenix.Param.to_param(record)
  rescue
    _ -> id
  end

  # key of the page -> text; the id of another record is not a text of this one
  defp texts(%resource{} = record) do
    references =
      for r <- Ash.Resource.Info.relationships(resource),
          r.type == :belongs_to,
          do: r.source_attribute

    for a <- Ash.Resource.Info.attributes(resource),
        not a.primary_key?,
        a.name not in references,
        text = text(Map.get(record, a.name)),
        into: %{},
        do: {Act.camel(a.name), text}
  end

  defp text(%Ash.CiString{} = text), do: to_string(text)
  defp text(text) when is_binary(text), do: if(String.valid?(text) and text != "", do: text)
  defp text(_value), do: nil

  defp own_texts(known) do
    often = known |> Enum.flat_map(&Enum.uniq(Map.values(&1.texts))) |> Enum.frequencies()

    for one <- known do
      own =
        for {_key, text} <- one.texts,
            often[text] == 1 and String.length(text) >= @text and not (text =~ @uuid),
            do: text

      Map.put(one, :own, own)
    end
  end

  ## the props of a page

  @doc "The props of all Vue components of the page, `[{name, value}]`; `:untracked`: LiveVue does not tell."
  def props(html) do
    vues = html |> LazyHTML.from_document() |> LazyHTML.query("[phx-hook=VueHook]")
    attribute = fn vue, name -> vue |> LazyHTML.attribute(name) |> List.first() || "" end

    if Enum.any?(vues, &untracked?(&1, attribute)) do
      :untracked
    else
      for vue <- vues,
          {name, value} <- LiveVue.Test.get_vue(html, id: attribute.(vue, "id")).props,
          do: {name, value}
    end
  end

  # what was sent after the first render came as a difference, which nobody has put together
  defp untracked?(vue, attribute) do
    attribute.(vue, "data-client-props") == "" and
      (attribute.(vue, "data-use-diff") == "true" or attribute.(vue, "data-streams-diff") != "")
  end

  ## what is in them

  @doc """
  `[{path, who, fields}]`: who is the name of a record, `:unnamed` for one that the test has not
  named, nil for a value that is no record, `:empty` for a prop with nothing in it.
  """
  def sightings(props, known) do
    for {prop, value} <- Enum.uniq(props),
        found <- prop(prop, value, known),
        uniq: true,
        do: found
  end

  defp prop(prop, value, _known) when value in [nil, "", [], %{}], do: [{prop, :empty, []}]

  defp prop(prop, value, known) do
    found = walk(prop, value, known)

    if List.keymember?(found, prop, 0),
      do: found,
      else: [{prop, nil, fields(value, known)} | found]
  end

  defp walk(path, list, known) when is_list(list), do: Enum.flat_map(list, &walk(path, &1, known))

  defp walk(path, map, known) when is_map(map),
    do: object(path, map, identify(map, known), known)

  defp walk(path, value, known),
    do: for(one <- known, is?(one, value, path), do: {path, one.name, []})

  defp object(path, map, who, known) do
    within =
      for {key, value} <- map,
          key not in ["id", "__dom_id"],
          found <- under(path, key, value, known) do
        found
      end

    # its own text tells nothing new
    within = Enum.reject(within, &(who != nil and elem(&1, 1) == who and elem(&1, 2) == []))
    if who, do: [{path, who, fields(map, known)} | within], else: within
  end

  defp under(path, key, value, known) do
    path = "#{path}.#{name(key)}"

    case Enum.find(known, &(&1.id == key and key =~ @uuid)) do
      nil -> walk(path, value, known)
      one when is_map(value) -> object(path, value, one.name, known)
      one -> [{path, one.name, []} | walk(path, value, known)]
    end
  end

  # which record an object is: nil for a part of the object around it
  defp identify(%{"id" => id} = map, known) when id != nil do
    case Enum.find(known, &(&1.id == to_string_id(id) and fits?(&1, map))) do
      nil -> :unnamed
      one -> one.name
    end
  end

  defp identify(map, known) do
    named =
      for {key, value} <- map,
          not is_map(value) and not is_list(value),
          one <- known,
          is?(one, value, key),
          uniq: true do
        one.name
      end

    case named do
      [name] -> name
      _none_or_several -> nil
    end
  end

  defp to_string_id(id) when is_binary(id) or is_integer(id), do: to_string(id)
  defp to_string_id(_id), do: nil

  # records of two resources may both have the id 1: then the texts of the same name decide
  defp fits?(%{id: id, texts: texts}, map) do
    id =~ @uuid or
      Enum.all?(texts, fn {key, text} ->
        shown = Map.get(map, key) || Map.get(map, Macro.underscore(key))
        not is_binary(shown) or shown == text
      end)
  end

  defp is?(one, value, path) when is_binary(value),
    do: value in one.own or (value == one.id and value =~ @uuid and not (path =~ @reference))

  defp is?(_one, _value, _path), do: false

  # the names of the fields; those of an object with no identity of its own as `owner.email`
  defp fields(list, known) when is_list(list),
    do: list |> Enum.flat_map(&fields(&1, known)) |> Enum.uniq() |> Enum.sort()

  defp fields(map, known) when is_map(map) do
    for {key, value} <- map,
        key != "__dom_id",
        field <- field(name(key), value, known),
        uniq: true do
      field
    end
    |> Enum.sort()
  end

  defp fields(_value, _known), do: []

  defp field(key, value, known) do
    parts = for part <- List.wrap(value), is_map(part), identify(part, known) == nil, do: part

    case fields(parts, known) do
      [] -> [key]
      fields -> Enum.map(fields, &"#{key}.#{&1}")
    end
  end

  defp name(key), do: if(key =~ @uuid or key =~ @counted, do: "*", else: key)

  ## as rows

  @doc """
  `[{cells, end of the line}]`. `pages`: who -> the sightings, or the cell of one who has no page. People
  who see different fields of a record have a line each.
  """
  def rows(pages, known) do
    seen =
      for {who, found} when is_list(found) <- pages,
          {path, name, fields} <- found,
          do: {who, path, name, fields}

    order = known |> Enum.map(& &1.name) |> Enum.with_index() |> Map.new()

    seen
    |> Enum.group_by(fn {_who, path, name, _fields} -> {path, name} end)
    |> Enum.reject(fn {{path, name}, _} ->
      name == :empty and Enum.any?(seen, &beside?(&1, path))
    end)
    |> Enum.sort_by(fn {{path, name}, _} -> {path, order[name] || map_size(order), name} end)
    |> Enum.flat_map(fn {{path, name}, found} ->
      by_person = Enum.group_by(found, &elem(&1, 0), &elem(&1, 3))

      fields =
        Map.new(by_person, fn {who, sets} ->
          {who, sets |> Enum.concat() |> Enum.uniq() |> Enum.sort()}
        end)

      for set <- pages |> Enum.map(&fields[elem(&1, 0)]) |> Enum.uniq(), set != nil do
        {cells(pages, &(name != :empty and fields[&1] == set)), line(path, name, set)}
      end
    end)
  end

  defp beside?({_who, path, name, _fields}, empty),
    do: name != :empty and (path == empty or String.starts_with?(path, empty <> "."))

  @doc "A row for each record that no person was given."
  def missing(pages, known) do
    seen =
      for {_who, found} when is_list(found) <- pages, {_path, name, _fields} <- found, do: name

    for one <- known,
        one.name not in seen,
        do: {cells(pages, fn _ -> false end), "#{one.name}  not on the page"}
  end

  defp cells(pages, sees?) do
    for {who, page} <- pages do
      cond do
        is_binary(page) -> page
        sees?.(who) -> "sees"
        true -> "-"
      end
    end
  end

  defp line(path, name, fields) do
    who = if name in [nil, :empty], do: "", else: ", #{name}"
    path <> who <> if(fields == [], do: "", else: "  {#{Enum.join(fields, ", ")}}")
  end

  @doc "Whether the prop shows records and none that the test has named: its lines tell of nobody's."
  def only_unnamed?(pages, prop) do
    names =
      for {_who, found} when is_list(found) <- pages,
          {path, name, _fields} <- found,
          path == prop or String.starts_with?(path, prop <> "."),
          name not in [nil, :empty],
          uniq: true,
          do: name

    names == [:unnamed]
  end

  ## addresses

  @doc "The addresses with the id of one record put in the place of another of its resource."
  def others(address, known) do
    for one <- known,
        in?(address, one.param),
        other <- known,
        other?(one, other, address),
        uniq: true do
      swap(address, one.param, other.param)
    end
  end

  @doc "Whether there is another record to put in the place of this one."
  def swapped?(address, param, known) do
    in?(address, param) and
      Enum.any?(known, fn one ->
        one.param == param and Enum.any?(known, &other?(one, &1, address))
      end)
  end

  defp other?(one, other, address),
    do:
      other.resource == one.resource and other.param not in [nil, one.param] and
        not in?(address, other.param)

  @doc "The address with the names of the records for their ids."
  def named(address, known),
    do:
      Enum.reduce(
        known,
        address,
        &if(in?(&2, &1.param), do: swap(&2, &1.param, to_string(&1.name)), else: &2)
      )

  defp in?(_address, nil), do: false
  defp in?(address, param), do: address =~ whole(param)
  defp swap(address, param, other), do: Regex.replace(whole(param), address, fn _ -> other end)

  # a whole part of the path or a whole value of the query
  defp whole(param), do: ~r/(?<=[\/=])#{Regex.escape(param)}(?=$|[\/?&#])/

  @doc "The parameters of an address that are ids: names -> values."
  def ids(%{} = params),
    do:
      for(
        {key, value} <- params,
        is_binary(value),
        value =~ @uuid or key =~ @reference,
        do: {key, value}
      )

  def ids(_not_from_the_router), do: []
end
