defmodule AshLiveVue.Fuzz.Step do
  @moduledoc false
  # One thing that the page may send, made by the random numbers of the process for what is on the
  # screen now. `note`: what is wrong with it, nil for a call that should be right.

  alias AshLiveVue.{Act, Kind, Run, Upload}
  alias AshLiveVue.Fuzz.{Records, Values}

  defstruct [:number, :kind, :name, :payload, :note, :act, again?: false, ok?: false, skipped: []]

  @wrong_of_100 25
  @again_of_100 20

  def new(screen, socket, fuzz) do
    %{acts: acts, state: states, parts: parts} = screen.__ash_screen__()
    seen = Records.seen(screen, socket.assigns)
    offered = &(&1 not in fuzz.except)
    acts = for name <- acts, offered.(name), do: screen.__ash_act__(to_string(name))
    parts = for {_kind, name} = part <- parts, offered.(name), do: part

    skipped =
      for {Run, name} <- parts, unknown_ask?(name, screen.__ash_part__(name), fuzz), do: name

    # what deletes is rare: nothing is left to act on after it
    steps =
      Enum.map(acts, &{often(&1, seen), fn -> act(&1, seen, socket, fuzz) end}) ++
        for(name <- states, offered.(name), do: {2, fn -> set(screen, name, seen, fuzz) end}) ++
        Enum.flat_map(parts, &part(&1, screen, socket, fuzz)) ++
        if(Enum.any?(acts, & &1.opts[:async]), do: [{1, &cancel/0}], else: []) ++
        [{1, fn -> stray(acts) end}]

    %{pick(steps).() | skipped: skipped}
  end

  defp pick(weighted) do
    at = :rand.uniform(weighted |> Enum.map(&elem(&1, 0)) |> Enum.sum())

    Enum.reduce_while(weighted, at, fn {weight, value}, at ->
      if at <= weight, do: {:halt, value}, else: {:cont, at - weight}
    end)
  end

  defp chance?(of_100), do: :rand.uniform(100) <= of_100

  ## act

  defp often(act, seen) do
    lacks? =
      Enum.any?(targets(act), fn {_, resource} -> Records.on_screen(resource, seen) == [] end)

    cond do
      lacks? -> 1
      Act.action(act).type == :destroy -> 2
      true -> 6
    end
  end

  # the inputs that are the id of a record, with its resource
  defp targets(act) do
    record = if Act.record?(act), do: [{"id", act.resource}], else: []

    record ++
      for i <- Act.inputs(act),
          resource = Records.resource(act, i.name),
          do: {Act.camel(i.name), resource}
  end

  @doc "A right input for the act, or nil: the screen has no record to act on."
  def input(act, seen, fuzz) do
    case fill(act, seen, fuzz) do
      {input, [], _rules, _targets} -> input
      _ -> nil
    end
  end

  # the inputs, and those of them that found no record on the screen
  defp fill(act, seen, fuzz) do
    names = for i <- Act.inputs(act), do: i.name
    rules = BothSides.Ash.form(act.resource, act.action, names)
    targets = Map.new(targets(act))
    given = fuzz.values[act.name] || %{}

    {input, missing} =
      act
      |> Act.inputs()
      |> Enum.filter(&(rules[&1.name].required or is_map_key(given, &1.name) or chance?(70)))
      |> Enum.map(fn i ->
        key = Act.camel(i.name)
        {key, right(i, rules[i.name], given[i.name], targets[key], seen)}
      end)
      |> with_id(targets["id"], given[:id], seen)
      |> Enum.split_with(&(not match?({_, {:none, _}}, &1)))

    input = Map.new(input ++ for({key, {:none, id}} <- missing, do: {key, id}))
    {input, missing, rules, targets}
  end

  defp act(act, seen, socket, fuzz) do
    {input, missing, rules, targets} = fill(act, seen, fuzz)

    {input, note} =
      cond do
        missing != [] -> {input, "#{missing |> hd() |> elem(0)}: no such record on the screen"}
        chance?(@wrong_of_100) -> act |> wrongs(rules, targets, input, seen) |> spoil(input)
        true -> {input, nil}
      end

    %__MODULE__{
      kind: :act,
      name: act.name,
      act: act,
      note: note,
      payload: call(act, input, socket),
      again?: act.opts[:once] == true and chance?(@again_of_100)
    }
  end

  @doc "What the page sends for the act."
  def call(act, input, socket) do
    # of the call, not of the seed: an answer that is kept is not for another run
    id = Ecto.UUID.generate()
    call = %{"act" => to_string(act.name), "id" => id, "input" => input}
    once = %{"id" => id, "left" => 60_000, "who" => Act.owner(socket.assigns)}
    if act.opts[:once], do: Map.put(call, "once", once), else: call
  end

  @doc "The same step as another call: an act with `once: true` is carried out again."
  def anew(%{payload: %{"once" => once} = payload} = step) do
    id = Ecto.UUID.generate()
    %{step | ok?: false, payload: %{payload | "id" => id, "once" => %{once | "id" => id}}}
  end

  def anew(step), do: %{step | ok?: false}

  defp with_id(inputs, nil, _given, _seen), do: inputs

  defp with_id(inputs, resource, given, seen),
    do: [{"id", right(nil, %{type: :id, nullable: false}, given, resource, seen)} | inputs]

  defp right(_input, _rule, [_ | _] = given, _resource, _seen), do: Enum.random(given)

  defp right(input, %{nullable: true} = rule, given, resource, seen) do
    if chance?(10), do: nil, else: right(input, %{rule | nullable: false}, given, resource, seen)
  end

  defp right(input, rule, _given, nil, seen), do: Values.right(rule, input, seen)

  defp right(_input, rule, _given, resource, seen) do
    case {Records.on_screen(resource, seen), rule.type} do
      {[], :list} -> []
      {[], _} -> {:none, Records.gone(resource)}
      {ids, :list} -> Enum.take_random(ids, :rand.uniform(3))
      {ids, _} -> Enum.random(ids)
    end
  end

  # each a {what is wrong, input -> input}
  defp wrongs(act, rules, targets, input, seen) do
    ids =
      for {key, resource} <- targets, {note, id} <- Records.wrong(resource, seen) do
        # an input that is a list of ids stays one
        id = if is_list(input[key]), do: [id], else: id
        {"#{key}: #{note}", &Map.put(&1, key, id)}
      end

    values =
      for i <- Act.inputs(act),
          key = Act.camel(i.name),
          {note, value} <- Values.wrong(rules[i.name]) do
        {"#{key}: #{note}", &Map.put(&1, key, value)}
      end

    left_out =
      for {name, %{required: true}} <- Enum.sort(rules),
          do: {"#{Act.camel(name)}: left out", &Map.delete(&1, Act.camel(name))}

    # ids as often as all the rest: that is where a screen is weakest
    more = [{"an input that the act does not have", &Map.put(&1, "fuzz", 1)} | left_out]
    Enum.reject([ids, values, more], &(&1 == []))
  end

  defp spoil(wrongs, input) do
    {note, change} = wrongs |> Enum.random() |> Enum.random()
    {change.(input), note}
  end

  ## the rest

  defp set(screen, name, seen, fuzz) do
    {default, opts} = screen.__ash_state__(name)

    right =
      fuzz.values[name] ||
        for(v <- Values.state(default, opts, seen), fits?(opts[:check], v), do: v)

    # a type written by hand is not checked by the screen, unless there is a `:check`
    closed? = is_map_key(fuzz.values, name) or (opts[:type] != nil and opts[:check] == nil)

    {value, note} =
      if right != [] and (closed? or not chance?(@wrong_of_100)),
        do: {Enum.random(right), nil},
        else: {Enum.random([nil, -1, "fuzz", %{}, [], true]), "maybe not of its kind"}

    %__MODULE__{
      kind: :set,
      name: name,
      note: note,
      payload: %{"set" => %{Act.camel(name) => value}}
    }
  end

  defp fits?(nil, _value), do: true

  defp fits?(check, value) do
    check.(value)
  rescue
    _ -> false
  end

  defp part({Upload, name}, _screen, _socket, _fuzz) do
    [{1, fn -> sent(:cancel, name, %{"cancel" => Enum.random([true, "0", "fuzz"])}) end}]
  end

  defp part({Run, name}, screen, socket, fuzz) do
    opts = screen.__ash_part__(name)
    keys = for {key, _} <- Kind.kept(socket, name) || %{}, do: to_string(key)
    some = fn -> Enum.take_random(["fuzz" | keys], :rand.uniform(3)) end
    stop = fn -> sent(:stop, name, %{"stop" => Enum.random([true, some.()])}) end

    ask = fn ->
      sent(:ask, name, %{"ask" => some.(), "with" => Enum.random(fuzz.values[name] || [%{}])})
    end

    if(opts[:stop], do: [{2, stop}], else: []) ++
      if opts[:ask] && not unknown_ask?(name, opts, fuzz), do: [{3, ask}], else: []
  end

  # only the application knows what its own kind of a part hears
  defp part(_other, _screen, _socket, _fuzz), do: []

  defp unknown_ask?(name, opts, fuzz),
    do: opts[:ask] != nil and opts[:ask_type] != nil and not is_map_key(fuzz.values, name)

  defp sent(kind, name, payload),
    do: %__MODULE__{kind: kind, name: name, payload: Map.put(payload, "part", to_string(name))}

  # one that runs would take the connection of the sandbox with it
  defp cancel, do: %__MODULE__{kind: :cancel, name: :act, payload: %{"cancel" => "fuzz"}}

  defp stray(acts) do
    payload =
      Enum.random(
        [
          %{"act" => "fuzz", "id" => "fuzz", "input" => %{}},
          %{"set" => %{"fuzz" => 1}},
          %{"part" => "fuzz", "stop" => true},
          %{"fuzz" => 1}
        ] ++ for(act <- acts, do: %{"act" => to_string(act.name), "id" => "fuzz", "input" => []})
      )

    %__MODULE__{kind: :stray, name: :stray, note: "the screen has no such", payload: payload}
  end

  ## as text

  def show(%{kind: kind, name: name, payload: payload} = step) do
    what =
      case step do
        %{kind: :act} -> "act #{inspect(name)} #{short(payload["input"])}"
        %{kind: :set} -> "set #{short(payload["set"])}"
        %{kind: :ask} -> "ask #{inspect(name)} #{short(payload["ask"])} #{short(payload["with"])}"
        %{kind: :stray} -> short(payload)
        _ -> "#{kind} #{inspect(name)} #{short(payload[to_string(kind)])}"
      end

    what <> if(step.note, do: "   # #{step.note}", else: "")
  end

  defp short(value), do: inspect(value, printable_limit: 120, limit: 20)
end
