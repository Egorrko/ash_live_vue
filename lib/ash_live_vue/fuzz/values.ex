defmodule AshLiveVue.Fuzz.Values do
  @moduledoc false
  # Values for one input by its rule (`BothSides.Ash.form/3`): right ones, and ones wrong in one way.

  @texts [
    "a",
    "Fuzz",
    "two words",
    "Ёлка и мёд",
    "🦔🦔",
    "<b>bold</b> & \"quoted\"",
    "it's 100%_",
    "42",
    "0",
    "fuzz@example.com",
    "https://example.com/fuzz?a=1",
    "fuzz-slug",
    "fuzz_name",
    "FUZZ",
    "fuzz",
    "ab",
    "#a1b2c3",
    "2024-02-29",
    "12:30",
    "+15550100",
    "example.com",
    "550e8400-e29b-41d4-a716-446655440000"
  ]

  @doc "A value that the rule lets through; `input` is the attribute or argument it is for."
  def right(%{type: :string} = rule, input, seen) do
    texts = Enum.shuffle(["Fuzz #{:rand.uniform(9_999)}" | @texts])
    # what is on the screen already: a name taken, a key that another list shows
    shown = if seen.texts != [] and :rand.uniform(5) == 1, do: [Enum.random(seen.texts)], else: []
    texts = Enum.map(shown ++ texts, &sized(&1, rule))
    Enum.find(texts, hd(texts), &(fits?(rule, &1) and takes?(input, &1)))
  end

  def right(%{type: :integer} = rule, _input, _seen), do: number(rule, [0, 1, 2, 7, 50, 1_000])

  def right(%{type: :float} = rule, _input, _seen) do
    n = number(rule, [0.0, 0.5, 1, 7.25, 1_000.5])

    cond do
      n == rule[:greater_than] -> n + 0.5
      n == rule[:less_than] -> n - 0.5
      true -> n
    end
  end

  def right(%{type: :boolean}, _input, _seen), do: Enum.random([true, false])
  def right(%{type: :one_of, one_of: values}, _input, _seen), do: Enum.random(values)

  def right(%{type: :list, items: items} = rule, input, seen) do
    least = rule[:min_length] || 0
    most = max(least, min(rule[:max_length] || 3, least + 3))

    item =
      input && %{input | type: elem(input.type, 1), constraints: input.constraints[:items] || []}

    for _ <- 1..Enum.random(least..most)//1, do: right(items, item, seen)
  rescue
    # a type of the application's own around a list
    _ -> []
  end

  def right(_any, nil, _seen), do: nil
  def right(_any, input, _seen), do: made(input.type, input.constraints || [])

  # by the generator of the type, with the numbers of this step
  defp made(type, constraints) do
    seed = {:rand.uniform(1_000_000), :rand.uniform(1_000_000), :rand.uniform(1_000_000)}
    opts = [initial_seed: seed, initial_size: 8, max_runs: 1, max_shrinking_steps: 0]

    {:error, %{original_failure: value}} =
      type |> Ash.Type.generator(constraints) |> StreamData.check_all(opts, &{:error, &1})

    # as the page would send it
    value |> Jason.encode!() |> Jason.decode!()
  rescue
    _ -> nil
  end

  defp number(rule, some) do
    some
    |> Enum.random()
    |> max(rule[:min] || rule[:greater_than] || 0)
    |> min(rule[:max] || rule[:less_than] || 1_000_000)
  end

  defp sized(text, rule) do
    short = (rule[:min_length] || 0) - String.length(text)
    text = if short > 0, do: text <> String.duplicate("a", short), else: text
    if most = rule[:max_length], do: text |> cut(most) |> String.trim(), else: text
  end

  # by the longest measure of the two that Ash has
  defp cut(text, most) do
    if text |> String.to_charlist() |> length() > most,
      do: text |> String.slice(0..-2//1) |> cut(most),
      else: text
  end

  defp fits?(rule, text) do
    text != "" and
      Enum.all?(rule[:match] || [], fn [source, flags | _] ->
        case Regex.compile(source, for(<<f <- flags>>, f in ~c"imsu", into: "", do: <<f>>)) do
          {:ok, regex} -> text =~ regex
          _ -> true
        end
      end)
  end

  # a constraint that `BothSides.Ash` leaves to the server is not in the rule
  defp takes?(nil, _text), do: true

  defp takes?(%{type: type, constraints: constraints}, text) do
    with {:ok, value} <- Ash.Type.cast_input(type, text, constraints),
         {:ok, _value} <- Ash.Type.apply_constraints(type, value, constraints),
         do: true,
         else: (_ -> false)
  end

  @doc "`{what is wrong, value}`, one of each way there is for such a rule."
  def wrong(rule),
    do: kind(rule) ++ limits(rule) ++ if(rule[:nullable], do: [], else: [{"nil", nil}])

  defp kind(%{type: :string}), do: [{"not a text", Enum.random([1, true, %{"a" => 1}, ["a"]])}]
  defp kind(%{type: :any}), do: [{"maybe not of its kind", Enum.random([1, "fuzz", %{}, []])}]
  defp kind(%{type: :list}), do: [{"not a list", Enum.random(["fuzz", 1, %{"a" => 1}])}]
  defp kind(_rule), do: [{"of another kind", Enum.random(["fuzz", "", %{"a" => 1}, []])}]

  defp limits(%{type: :string} = rule) do
    most = rule[:max_length]

    [
      {"empty", ""},
      {"blank", "   "},
      if(most,
        do: {"longer than #{most}", String.duplicate("a", most + 1)},
        else: {"very long", String.duplicate("long ", 2_000)}
      )
    ]
  end

  defp limits(%{type: type} = rule) when type in [:integer, :float] do
    [
      if(n = rule[:max] || rule[:less_than],
        do: {"more than #{n}", n + 1},
        else: {"huge", 10 ** 19}
      ),
      if(n = rule[:min] || rule[:greater_than],
        do: {"less than #{n}", n - 1},
        else: {"negative", -1}
      )
    ]
  end

  defp limits(%{type: :list, items: items} = rule) do
    if(n = rule[:max_length], do: [{"more than #{n}", List.duplicate(nil, n + 1)}], else: []) ++
      for {note, value} <- kind(items), do: {"with one #{note}", [value]}
  end

  defp limits(_rule), do: []

  @doc "What a page may set a state to, by its default."
  def state(default, opts, _seen) when opts != [] and is_map(default), do: [default]
  def state(default, _opts, _seen) when is_boolean(default), do: [true, false]
  def state(default, _opts, _seen) when is_integer(default), do: [default, 0, 1, 7, 50, 1_000]
  def state(default, _opts, _seen) when is_float(default), do: [default, 0, 0.5, 100]
  def state(default, _opts, seen) when is_binary(default), do: [default, "", "fuzz" | seen.texts]
  def state(nil, opts, seen), do: if(opts[:type], do: [nil], else: [nil | seen.ids ++ seen.texts])
  def state(default, _opts, _seen), do: [default]
end
