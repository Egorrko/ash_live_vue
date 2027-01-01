defmodule AshLiveVue.Gen do
  @moduledoc false
  # A screen -> its typed client, `<out>/teams-live.ts`; beside them the types that have a name
  # (`AshLiveVue.Types`) and the runtime of the page.

  alias AshLiveVue.{Act, Check, Mistake, Type, Types, Was}

  @head "// Written by ash_live_vue on `mix compile`. Do not edit.\n"

  def screen_name(module), do: module |> Module.split() |> List.last()

  @doc """
  Writes the clients of `screens` and the `types` of the application to `out`; returns
  `[{module, mistake}]` of what is wrong.
  """
  def write(screens, out, types \\ []) do
    File.mkdir_p!(out)
    given = types |> Types.given() |> Map.keys()

    {clients, problems} =
      Enum.reduce(screens, {[], []}, fn module, {clients, problems} ->
        case build(module, given) do
          {:ok, client} ->
            # a screen with nothing to call needs no client
            {if(calls?(module), do: clients ++ [client], else: clients), problems}

          {:error, mistakes} ->
            {clients, problems ++ Enum.map(mistakes, &{module, &1})}
        end
      end)

    {files, more} =
      case Types.mistakes(types) do
        [] -> named(clients, types)
        mistakes -> {%{}, mistakes}
      end

    problems = problems ++ Enum.map(more, &{nil, &1})
    files = Map.merge(runtime(), files)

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

  # the files with the names of their types: a name depends on all of them
  defp named(clients, types) do
    taken = for c <- clients, {:ts, type, _} <- c.imports, name <- names(type), do: name
    types = Types.new(Enum.map(clients, & &1.body), types, taken)
    files = Map.new(clients, &finish(&1, types))
    own = Types.file(types)
    {if(own, do: Map.put(files, "types.ts", @head <> own), else: files), []}
  rescue
    error in ArgumentError -> {%{}, [Mistake.new(nil, Exception.message(error))]}
  end

  defp build(module, given) do
    case Check.mistakes(module) do
      [] -> {:ok, client(module, given)}
      mistakes -> {:error, mistakes}
    end
  rescue
    # of a declaration that cannot even be read: a function of its options raises
    error in [ArgumentError, UndefinedFunctionError, FunctionClauseError] ->
      {:error, [Mistake.new(nil, "#{inspect(module)}: #{Exception.message(error)}")]}
  end

  defp calls?(module) do
    %{acts: acts, state: state} = screen = module.__ash_screen__()

    acts != [] or state != [] or stops(module, screen.parts) != [] or
      asks(module, screen.parts) != []
  end

  # the runs that the page may stop
  defp stops(module, parts) do
    for {AshLiveVue.Run, name} <- parts, module.__ash_part__(name)[:stop], do: to_string(name)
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
      "edit.ts" => @head <> File.read!(Path.join(priv, "edit.ts")),
      "form.js" => File.read!(Path.join(priv, "form.js")),
      "form.d.ts" => File.read!(Path.join(priv, "form.d.ts")),
      "runtime.js" => File.read!(Path.join(priv, "runtime.js"))
    }
  end

  @doc "The client of one screen, `{name, text}`."
  def file(module) do
    client = client(module, [])
    finish(client, Types.new([client.body]))
  end

  defp finish(%{file: file, module: module, imports: imports, body: body}, types) do
    text = """
    #{@head}// The acts of #{inspect(module)}.
    import type { ScreenSpec } from "./screen"
    #{imports(imports ++ Types.imports(body, types))}
    #{Types.resolve(body, types)}\
    """

    {file, text}
  end

  defp client(module, given) do
    %{name: name, acts: acts, state: state, parts: parts} = module.__ash_screen__()

    acts = for a <- acts, do: module.__ash_act__(to_string(a))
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

    states = Enum.map(state, &elem(module.__ash_state__(&1), 1)[:type])
    imports = Enum.map(acts, & &1.opts[:returns]) ++ states ++ Keyword.values(asks)

    body = """
    export type #{name}Acts = {
    #{Enum.map_join(acts, "\n", &act_type(&1, given))}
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

    %{file: dashed(name) <> ".ts", module: module, imports: imports, body: body}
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

  @doc false
  def imports(types) do
    for({:ts, type, from} <- types, from != nil, name <- names(type), do: {from, name})
    |> Enum.uniq()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.map_join("\n", fn {from, types} ->
      "import type { #{Enum.join(types, ", ")} } from #{inspect(from)}"
    end)
  end

  # the names of a type to import: `Record<string, Row[]>` asks for `Row`
  def names(type) do
    ~r/\b[A-Z]\w*/
    |> Regex.scan(type)
    |> List.flatten()
    |> Enum.reject(&(&1 in ~w(Record Array Partial Pick Omit Readonly Map Set Date)))
  end

  defp act_type(act, given) do
    fields =
      case fields(act) do
        [] -> ""
        names -> "; fields: #{Enum.map_join(names, " | ", &inspect/1)}"
      end

    "  #{act.name}: { input: #{input_type(act, given)}; data: #{data_type(act, given)}#{fields} }"
  end

  # what `useEdit` compares with the record
  defp fields(act), do: for(field <- Was.fields(act), do: Act.camel(field.name))

  defp input_type(act, given) do
    action = Act.action(act)
    id = if Act.record?(act), do: ["id: string"], else: []

    inputs =
      for i <- Act.inputs(act) do
        optional = if Check.required?(action, i), do: "", else: "?"

        ts =
          i.type |> Type.ts(i.constraints, side: :in, given: given) |> Type.nullable(i.allow_nil?)

        "#{Act.camel(i.name)}#{optional}: #{ts}"
      end

    case id ++ inputs do
      [] -> "Record<string, never>"
      all -> "{ #{Enum.join(all, "; ")} }"
    end
  end

  defp data_type(act, given) do
    case Act.returns(act) do
      nil ->
        "null"

      :id ->
        "{ id: string }"

      {:ts, type, _from} ->
        type

      {type, constraints} ->
        type
        |> Ash.Type.get_type()
        |> Type.ts(constraints, side: :out, given: given)
        |> Type.nullable(Act.empty?(act))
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
        fields: with([] <- fields(act), do: nil),
        form: form
      ]
      |> Enum.filter(&elem(&1, 1))
      |> Enum.map_join(", ", fn {k, v} -> "#{k}: #{json(v)}" end)

    "    #{act.name}: { #{spec} },"
  end

  # the keys in one order: the file changes only when the action does
  @doc false
  def json(%{} = map) when not is_struct(map) do
    map = map |> Enum.map(fn {k, v} -> {to_string(k), v} end) |> Enum.sort()
    "{ #{Enum.map_join(map, ", ", fn {k, v} -> "#{Jason.encode!(k)}: #{json(v)}" end)} }"
  end

  def json(value), do: Jason.encode!(value)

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

  @doc false
  def dashed(name), do: name |> Macro.underscore() |> String.replace(["_", "/"], "-")
end
