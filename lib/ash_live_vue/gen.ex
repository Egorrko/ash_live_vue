defmodule AshLiveVue.Gen do
  @moduledoc false
  # A screen -> its typed client, `<out>/teams-live.ts`; beside them the runtime of the page.

  alias AshLiveVue.{Act, Type}

  @head "// Written by ash_live_vue on `mix compile`. Do not edit.\n"

  def screen_name(module), do: module |> Module.split() |> List.last()

  @doc "Writes the clients of `screens` to `out`; returns `[{module, text}]` of what is wrong."
  def write(screens, out) do
    File.mkdir_p!(out)

    {files, problems} =
      Enum.reduce(screens, {runtime(), []}, fn module, {files, problems} ->
        try do
          {name, text} = file(module)
          # a screen with nothing to call needs no client
          files = if calls?(module), do: Map.put(files, name, text), else: files
          {files, problems}
        rescue
          error in [ArgumentError, UndefinedFunctionError] ->
            {files, [{module, Exception.message(error)} | problems]}
        end
      end)

    for {name, text} <- files,
        path = Path.join(out, name),
        File.read(path) != {:ok, text},
        do: File.write!(path, text)

    # the client of a screen that is no more
    for path <- Path.wildcard(Path.join(out, "*.ts")),
        Path.basename(path) not in Map.keys(files),
        problems == [],
        File.read!(path) |> String.starts_with?(@head),
        do: File.rm!(path)

    problems
  end

  defp calls?(module) do
    %{acts: acts, state: state} = screen = module.__ash_screen__()

    acts != [] or state != [] or stops(module, screen.parts) != [] or
      asks(module, screen.parts) != []
  end

  # the runs that the page may stop
  defp stops(module, parts) do
    for {AshLiveVue.Run, name} <- parts, opts = module.__ash_part__(name), opts[:stop] do
      if opts[:next] && not is_function(opts[:stop]),
        do:
          raise(
            ArgumentError,
            "run #{inspect(name)} has :next: its :stop gives the stopped entry"
          )

      to_string(name)
    end
  end

  # the runs that the page may ask for, with the type of the options
  defp asks(module, parts) do
    for {AshLiveVue.Run, name} <- parts,
        opts = module.__ash_part__(name),
        opts[:ask],
        do: {name, opts[:ask_type]}
  end

  defp runtime do
    priv = :code.priv_dir(:ash_live_vue)

    %{
      "screen.ts" => @head <> File.read!(Path.join(priv, "screen.ts")),
      "form.js" => File.read!(Path.join(priv, "form.js")),
      "form.d.ts" => File.read!(Path.join(priv, "form.d.ts")),
      "runtime.js" => File.read!(Path.join(priv, "runtime.js"))
    }
  end

  def file(module) do
    %{name: name, acts: acts, state: state, data: data, parts: parts} = module.__ash_screen__()

    for n <- data ++ Keyword.values(parts),
        on <- AshLiveVue.on(module, n),
        r = AshLiveVue.resource(on),
        do: notifier!(r)

    acts = for a <- acts, do: module.__ash_act__(to_string(a))
    Enum.each(acts, &Act.check!/1)
    stops = stops(module, parts)
    asks = asks(module, parts)

    may =
      case {stops, asks} do
        {[], []} -> ""
        {_, []} -> ", " <> stops_type(stops)
        _ -> ", #{stops_type(stops)}, #{name}Asks"
      end

    asks_line = if asks != [], do: "export type #{name}Asks = #{asks_type(asks)}\n", else: ""

    var = String.replace(name, ~r/^[A-Z]/, &String.downcase/1)

    text = """
    #{@head}// The acts of #{inspect(module)}.
    import type { ScreenSpec } from "./screen"
    #{imports(Enum.map(acts, & &1.opts[:returns]) ++ Enum.map(state, &elem(module.__ash_state__(&1), 1)[:type]) ++ Keyword.values(asks))}
    export type #{name}Acts = {
    #{Enum.map_join(acts, "\n", &act_type/1)}
    }
    export type #{name}State = #{state_type(module, state)}
    #{asks_line}
    export const #{var}: ScreenSpec<#{name}Acts, #{name}State#{may}> = {
      name: #{inspect(name)},
      acts: {
    #{Enum.map_join(acts, "\n", &act_spec/1)}
      },
    }
    """

    {dashed(name) <> ".ts", text}
  end

  defp stops_type([]), do: "never"
  defp stops_type(stops), do: Enum.map_join(stops, " | ", &inspect/1)

  defp asks_type(asks) do
    fields =
      Enum.map_join(asks, "; ", fn
        {name, {:ts, type, _from}} -> "#{name}: #{type}"
        {name, nil} -> "#{name}: Record<string, never>"
      end)

    "{ #{fields} }"
  end

  defp notifier!(resource) do
    if AshLiveVue.Notifier not in Ash.Resource.Info.notifiers(resource),
      do:
        raise(
          ArgumentError,
          "add #{inspect(AshLiveVue.Notifier)} to the notifiers of #{inspect(resource)}"
        )
  end

  defp imports(types) do
    for({:ts, type, from} <- types, from != nil, name <- names(type), do: {from, name})
    |> Enum.uniq()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.map_join("\n", fn {from, types} ->
      "import type { #{Enum.join(types, ", ")} } from #{inspect(from)}"
    end)
  end

  # the names of a type to import: `Record<string, Row[]>` asks for `Row`
  defp names(type) do
    ~r/\b[A-Z]\w*/
    |> Regex.scan(type)
    |> List.flatten()
    |> Enum.reject(&(&1 in ~w(Record Array Partial Pick Omit Readonly Map Set Date)))
  end

  defp act_type(act) do
    "  #{act.name}: { input: #{input_type(act)}; data: #{data_type(act)} }"
  end

  defp input_type(act) do
    action = Act.action(act)
    id = if Act.record?(act), do: ["id: string"], else: []

    inputs =
      for i <- Act.inputs(act) do
        optional = if required?(action, i), do: "", else: "?"
        ts = i.type |> Type.ts(i.constraints) |> Type.nullable(i.allow_nil?)
        "#{Act.camel(i.name)}#{optional}: #{ts}"
      end

    case id ++ inputs do
      [] -> "Record<string, never>"
      all -> "{ #{Enum.join(all, "; ")} }"
    end
  end

  # an update leaves an attribute it was not given as it is; an argument has no such reading
  defp required?(action, %Ash.Resource.Actions.Argument{} = i),
    do: not i.allow_nil? and i.default == nil and action != nil

  defp required?(action, i),
    do:
      action.type == :create and not i.allow_nil? and i.default == nil and
        i.name not in action.allow_nil_input

  defp data_type(act) do
    case Act.returns(act) do
      nil -> "null"
      :id -> "{ id: string }"
      {:ts, type, _from} -> type
      {type, constraints} -> type |> Type.ts(constraints) |> Type.nullable(Act.empty?(act))
    end
  end

  defp act_spec(act) do
    kind = if act.opts[:instant], do: Act.action(act).type
    names = for i <- Act.inputs(act), do: i.name

    form =
      act.resource
      |> BothSides.Ash.form(act.action, names)
      |> Map.new(fn {k, v} -> {Act.camel(k), v} end)

    spec =
      [
        instant: kind,
        once: act.opts[:once],
        later: act.opts[:async],
        partial: Act.action(act).type == :update,
        form: form
      ]
      |> Enum.filter(&elem(&1, 1))
      |> Enum.map_join(", ", fn {k, v} -> "#{k}: #{json(v)}" end)

    "    #{act.name}: { #{spec} },"
  end

  # the keys in one order: the file changes only when the action does
  defp json(%{} = map) when not is_struct(map) do
    map = map |> Enum.map(fn {k, v} -> {to_string(k), v} end) |> Enum.sort()
    "{ #{Enum.map_join(map, ", ", fn {k, v} -> "#{Jason.encode!(k)}: #{json(v)}" end)} }"
  end

  defp json(value), do: Jason.encode!(value)

  defp state_type(_module, []), do: "Record<string, never>"

  defp state_type(module, state) do
    body =
      Enum.map_join(state, "; ", fn name ->
        {default, opts} = module.__ash_state__(name)

        ts =
          case opts[:type] do
            {:ts, type, _from} -> type
            nil -> of_value(default)
          end

        "#{Act.camel(name)}: #{ts}"
      end)

    "{ #{body} }"
  end

  defp of_value(v) when is_boolean(v), do: "boolean"
  defp of_value(v) when is_number(v), do: "number"
  defp of_value(v) when is_binary(v), do: "string"
  defp of_value(v) when is_map(v), do: "Record<string, unknown>"
  defp of_value(_v), do: "unknown"

  defp dashed(name), do: name |> Macro.underscore() |> String.replace(["_", "/"], "-")
end
