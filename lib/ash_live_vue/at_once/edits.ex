defmodule AshLiveVue.AtOnce.Edits do
  @moduledoc false
  # Two calls at once that differ in one input: is what each has written still there after both?
  #
  # The rows after the two are held against those after each call alone. Where a value is the one that
  # the second leaves alone, and the first alone leaves another, the first is lost: it is as if that
  # person had never pressed. A document that keeps both is equal to neither.

  alias AshLiveVue.AtOnce.Copy

  @uuid ~r/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i

  @doc "The rows of the copy, `%{table => %{key => row}}`, to compare with others by `lost/2`."
  def rows(copy, known \\ nil) do
    rows = Copy.rows(copy)
    known = known || ids(rows)

    for {table, all} <- rows, into: %{} do
      {table, for({key, row} <- all, into: %{}, do: {key, same(row, known)})}
    end
  end

  @doc "The ids in the rows: one that is not among them has been made by the call."
  def ids(rows), do: rows |> walk([]) |> MapSet.new()

  defp walk(%{} = map, ids), do: Enum.reduce(map, ids, fn {_, value}, ids -> walk(value, ids) end)
  defp walk([_ | _] = list, ids), do: Enum.reduce(list, ids, &walk/2)
  defp walk(text, ids) when is_binary(text), do: if(text =~ @uuid, do: [text | ids], else: ids)
  defp walk(_value, ids), do: ids

  # a new id and the time of now are another at every call, and tell nothing
  defp same(%{} = map, known), do: Map.new(map, fn {key, value} -> {key, same(value, known)} end)
  defp same(list, known) when is_list(list), do: Enum.map(list, &same(&1, known))

  defp same(text, known) when is_binary(text) do
    cond do
      text =~ @uuid -> if text in known, do: text, else: :new
      now?(text) -> :now
      true -> text
    end
  end

  defp same(value, _known), do: value

  defp now?(<<_::binary-size(4), "-", _::binary>> = text) do
    at =
      with {:error, _} <- NaiveDateTime.from_iso8601(text), do: nil

    match?({:ok, _}, at) and
      abs(NaiveDateTime.diff(elem(at, 1), NaiveDateTime.utc_now())) < 3_600 * 15
  end

  defp now?(_text), do: false

  @doc """
  Where the edit of one of the two is lost: `{:first | :second, "table.column"}`, or nil. `again` is
  the first call alone once more: what differs then is chance.
  """
  def lost(before, %{first: first, again: again, second: second, both: both}) do
    Enum.find_value(Enum.sort(both), fn {table, rows} ->
      [before, first, again, second] = for all <- [before, first, again, second], do: all[table]

      changed(table, before, first, again, second, rows) ||
        added(table, before, first, again, second, rows)
    end)
  end

  # the rows that were there
  defp changed(table, before, first, again, second, both) do
    Enum.find_value(Enum.sort(before), fn {key, was} ->
      with %{} = a <- first[key],
           %{} = b <- second[key],
           %{} = c <- again[key],
           %{} = now <- both[key] do
        Enum.find_value(Enum.sort(was), fn {column, was} ->
          if a[column] == c[column],
            do: at(who(was, a[column], b[column], now[column]), "#{table}.#{column}")
        end)
      else
        _gone -> nil
      end
    end)
  end

  # the new ones, whatever their keys: one row where each alone makes its own
  defp added(table, before, first, again, second, both) do
    [a, c, b, now] =
      for rows <- [first, again, second, both],
          do: rows |> Map.drop(Map.keys(before)) |> Map.values()

    columns =
      for {column, _} <- List.first(a, %{}), values(a, column) == values(c, column), do: column

    [a, b, now] =
      for rows <- [a, b, now], do: rows |> Enum.map(&Map.take(&1, columns)) |> Enum.sort()

    at(who([], a, b, now), table)
  end

  defp values(rows, column), do: rows |> Enum.map(& &1[column]) |> Enum.sort()

  defp at(nil, _where), do: nil
  defp at(who, where), do: {who, where}

  defp who(_was, same, same, _now), do: nil
  defp who(was, first, second, second) when first != was, do: :first
  defp who(was, first, second, first) when second != was, do: :second
  defp who(_was, _first, _second, _now), do: nil

  @doc """
  The acts among `names` that the pages of this screen call with what each field was: by `useEdit`, or by
  a `was:` of its own in the call. `file` is that of the screen, `tools-live`: a page that takes only
  another screen from its file is not asked.
  """
  def guarded(names, folder, file) do
    text =
      for path <- files(folder),
          text = File.read!(path),
          of?(text, file),
          into: "",
          do: text <> "\n"

    for name <- names,
        text =~ ~r/\buseEdit\(\s*[\w.]*\b#{name}\b/ or was?(text, name),
        do: name
  end

  defp of?(text, file) do
    screens = Regex.scan(~r{/([\w-]+-live)["']}, text, capture: :all_but_first)
    screens == [] or [file] in screens
  end

  # inside the brackets of this call, not in the next one
  defp was?(text, name) do
    ~r/\b#{name}(\((?:[^()]++|(?1))*+\))/
    |> Regex.scan(text, capture: :all_but_first)
    |> Enum.any?(fn [call] -> call =~ ~r/\bwas:/ end)
  end

  defp files(folder) do
    case File.ls(folder) do
      {:ok, names} ->
        Enum.flat_map(names, fn name ->
          path = Path.join(folder, name)

          cond do
            name in ["node_modules", "vendor"] -> []
            Path.extname(name) in [".vue", ".ts", ".js"] -> [path]
            true -> files(path)
          end
        end)

      _no_folder ->
        []
    end
  end
end
