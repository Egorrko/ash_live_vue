defmodule AshLiveVue.Check do
  @moduledoc false
  # What a screen declares, checked when its client is written: every mistake at once, each with its
  # place (`AshLiveVue.Mistake`). A mistake here would be a refusal with no reason on the screen.

  alias Ash.Resource.Info
  alias AshLiveVue.{Act, Mistake, Notifier, Run}

  @act ~w(refused actor add hide read show returns then files instant once async)a
  @data ~w(on async loading failed)a
  @state ~w(type check)a
  @run ~w(start on value show keep part stop ask ask_type refused runner ids next changed)a

  @functions %{
    actor: {[1], "(assigns) -> actor"},
    add: {[1], "(assigns) -> inputs"},
    show: {[2], "(result, assigns) -> answer"},
    # of a run
    shown: {[1], "(entries) -> value"},
    then: {[2, 3], "(answer, socket) or (answer, socket, result) -> socket"},
    loading: {[1], "(assigns) -> value"},
    failed: {[2], "(assigns, reason) -> value"},
    check: {[1], "(value) -> boolean"},
    start: {[2], "(assigns, keys) -> entries"},
    value: {[1], "(result) -> value"},
    part: {[2], "(value, part) -> value"},
    ask: {[3], "(socket, keys, options) -> socket"},
    ids: {[1], "(entry) -> ids"},
    next: {[4], "(entry, message, key, assigns) -> entry"},
    changed: {[4], "(socket, key, old, new) -> socket"}
  }

  @doc "The mistakes of a screen."
  @spec mistakes(module()) :: [Mistake.t()]
  def mistakes(screen) do
    %{data: data, acts: acts, state: state, parts: parts} = screen.__ash_screen__()

    twice(screen, data, state, parts) ++
      Enum.flat_map(data, &data(screen, &1)) ++
      Enum.flat_map(state, &state(screen, &1)) ++
      Enum.flat_map(parts, fn {kind, name} -> part(screen, kind, name) end) ++
      Enum.flat_map(acts, &act(screen.__ash_act__(to_string(&1))))
  end

  ## names

  defp twice(screen, data, state, parts) do
    names =
      Enum.flat_map(data, fn name -> for n <- List.wrap(name), do: {n, {:data, name}} end) ++
        Enum.map(state, &{&1, {:state, &1}}) ++ Enum.map(parts, fn {_, n} -> {n, {:part, n}} end)

    for {name, [first, second | _]} <-
          Enum.group_by(names, &elem(&1, 0), &elem(&1, 1)) do
      Mistake.new(at(screen, second), "the assign #{inspect(name)} is declared twice",
        word: name,
        note: "first at #{Mistake.place(at(screen, first))}; the later one writes over it",
        help: "give one of them another name"
      )
    end
  end

  defp at(screen, {kind, name}), do: screen.__ash_at__(kind, name)

  ## data

  defp data(screen, name) do
    {loader, opts} = screen.__ash_data__(name)
    at = at(screen, {:data, name})
    what = "data #{inspect(name)}"

    options(at, what, opts, @data) ++
      functions(at, what, opts) ++
      if(is_function(loader, 1),
        do: [],
        else: [
          Mistake.new(at, "the loader of #{what} is #{shape(loader)}",
            help: "a loader takes the assigns: `&load/1`"
          )
        ]
      ) ++
      for(
        key <- [:loading, :failed],
        opts[key] && !opts[:async],
        do:
          Mistake.new(at, "`#{key}:` of #{what} is never used: the data is not read in a task",
            word: key,
            help: "add `async: true`, or take `#{key}:` out"
          )
      ) ++ on(screen, name, at, what)
  end

  # a resource whose changes nobody hears leaves the screen stale, in silence
  defp on(screen, name, at, what) do
    for source <- AshLiveVue.on(screen, name), resource = AshLiveVue.resource(source) do
      cond do
        not resource?(resource) ->
          [not_resource(at, "#{what} waits for changes of", resource)]

        Notifier not in Info.notifiers(resource) ->
          [
            Mistake.new(
              at,
              "#{what} waits for changes of #{inspect(resource)}, which tells of none",
              word: resource,
              help:
                "add #{inspect(Notifier)} to the notifiers of #{inspect(resource)}:\n" <>
                  "use Ash.Resource, notifiers: [#{inspect(Notifier)}], ..."
            )
          ]

        true ->
          narrowed(source, at, what)
      end
    end
    |> Enum.concat()
  end

  # a name that is not in the message never matches
  defp narrowed({resource, owner}, at, what) do
    told = Notifier.keys(resource)

    for {name, _} <- owner, name not in told do
      Mistake.new(
        at,
        "#{what} waits for changes of #{inspect(resource)} by #{inspect(name)}, which no change tells",
        word: name,
        note: "it tells #{Mistake.list(told)}",
        help: [
          Mistake.near(name, told),
          "`on: [#{resource |> Module.split() |> List.last()}]` hears all of them, the loader picks its own"
        ]
      )
    end
  end

  defp narrowed(_resource, _at, _what), do: []

  ## state

  defp state(screen, name) do
    {_default, opts} = screen.__ash_state__(name)
    at = at(screen, {:state, name})
    what = "state #{inspect(name)}"

    options(at, what, opts, @state) ++
      functions(at, what, opts) ++ typescript(at, what, opts, :type)
  end

  ## parts

  defp part(screen, Run, name) do
    opts = screen.__ash_part__(name)
    at = at(screen, {:part, name})
    what = "run #{inspect(name)}"

    options(at, what, opts, @run) ++
      functions(at, what, opts, true) ++
      typescript(at, what, opts, :ask_type) ++
      on(screen, name, at, what) ++
      List.wrap(
        cond do
          opts[:next] && opts[:stop] && not is_function(opts[:stop], 1) ->
            Mistake.new(at, "#{what} has `next:` and does not say what a stopped entry is",
              word: :stop,
              help: "`stop: &stopped/1` gets the entry and gives the stopped one"
            )

          opts[:ask_type] && !opts[:ask] ->
            Mistake.new(at, "`ask_type:` of #{what} is never used: the page may not ask",
              word: :ask_type,
              help: "add `ask: &asked/3`"
            )

          true ->
            nil
        end
      )
  end

  defp part(screen, _kind, name),
    do: on(screen, name, at(screen, {:part, name}), "part #{inspect(name)}")

  ## acts

  @doc "The mistakes of one act."
  @spec act(%Act{}) :: [Mistake.t()]
  def act(%Act{resource: resource, action: name, at: at, opts: opts} = act) do
    what = "act #{inspect(act.name)}"

    cond do
      not resource?(resource) ->
        [not_resource(at, "#{what} is of", resource)]

      Info.action(resource, name) == nil ->
        names = for a <- Info.actions(resource), do: a.name

        [
          Mistake.new(at, "#{what} calls #{inspect(resource)}.#{name}, there is no such action",
            word: name,
            note: "it has #{Mistake.list(names)}",
            help: Mistake.near(name, names)
          )
        ]

      true ->
        options(at, what, opts, @act) ++
          functions(at, what, opts) ++ inputs(act, what) ++ answer(act, what) ++ rules(act, what)
    end
  end

  defp inputs(%{resource: resource, action: name, at: at, opts: opts} = act, what) do
    action = Act.action(act)
    all = Act.inputs(%{act | opts: Keyword.delete(opts, :hide)})
    names = Enum.map(all, & &1.name)
    private = for a <- action.arguments, not a.public?, do: a.name
    takes = "#{inspect(resource)}.#{name} takes #{Mistake.list(names)}"

    wrong =
      for hidden <- List.wrap(opts[:hide]), hidden not in names do
        if hidden in private,
          do:
            Mistake.new(at, "#{what} hides #{inspect(hidden)}, which no page sees",
              word: hidden,
              help: "it is `public?: false`: take it out of `hide:`"
            ),
          else:
            Mistake.new(at, "#{what} hides #{inspect(hidden)}, the action takes no such input",
              word: hidden,
              note: takes,
              help: Mistake.near(hidden, names)
            )
      end

    # no page can give it, and the server does not: every call would be refused. Of an attribute
    # nobody knows: a change of the action may set it
    never =
      for %Ash.Resource.Actions.Argument{} = i <- all,
          i.name in List.wrap(opts[:hide]),
          opts[:add] == nil,
          required?(action, i) do
        Mistake.new(at, "#{what} hides #{inspect(i.name)}, which the action requires",
          word: i.name,
          note: "nobody gives it: every call would be refused",
          help: "`add: &%{#{i.name}: ...}` fills it in from the assigns"
        )
      end

    files =
      for file <- opts[:files] || [] do
        arguments = Enum.map(action.arguments, & &1.name)
        argument = Enum.find(action.arguments, &(&1.name == file))

        cond do
          argument == nil ->
            Mistake.new(at, "#{what} has no argument #{inspect(file)} for its file",
              word: file,
              note: "the arguments of the action: #{Mistake.list(arguments)}",
              help:
                Mistake.near(file, arguments) ||
                  "argument #{inspect(file)}, :file, public?: false"
            )

          argument.public? ->
            Mistake.new(at, "the page could name a path in #{inspect(file)} of #{what}",
              word: file,
              note:
                "the argument takes a file, and a path from the page opens any file of the server",
              help: "argument #{inspect(file)}, :file, public?: false"
            )

          true ->
            nil
        end
      end

    wrong ++ never ++ Enum.reject(files, &is_nil/1)
  end

  @doc "An input the caller must give; an update leaves an attribute it was not given as it is."
  def required?(_action, %Ash.Resource.Actions.Argument{} = i),
    do: not i.allow_nil? and i.default == nil

  def required?(action, i),
    do:
      action.type == :create and not i.allow_nil? and i.default == nil and
        i.name not in action.allow_nil_input

  defp answer(%{at: at, opts: opts} = act, what) do
    type = typescript(at, what, opts, :returns)

    lost =
      if (type == [] and opts[:show]) && Act.returns(act) == nil do
        [
          Mistake.new(at, "the answer that `show:` of #{what} makes does not reach the page",
            word: :show,
            note: "#{Act.action(act).type} actions answer nothing by themselves",
            help: "say its type: `returns: {:ts, \"Row[]\", \"@/lib/rows\"}`"
          )
        ]
      end

    type ++ List.wrap(lost)
  end

  defp rules(%{resource: resource, action: name, at: at, opts: opts} = act, what) do
    action = Act.action(act)
    changes = for %{change: {module, _}} <- Info.action_changes(resource, action), do: module
    reads = for a <- Info.actions(resource), a.type == :read, do: a.name
    new = &Mistake.new(at, &1, &2)

    [
      Info.authorizers(resource) == [] &&
        new.("anybody could call #{what}: #{inspect(resource)} has no authorizer",
          word: resource,
          help:
            "use Ash.Resource, authorizers: [Ash.Policy.Authorizer], ...\n" <>
              "and a policy: policy action(#{inspect(name)}) do authorize_if ... end"
        ),
      opts[:read] && opts[:read] not in reads &&
        new.("`read:` of #{what} names #{inspect(opts[:read])}, which is no read action",
          word: opts[:read],
          note: "#{inspect(resource)} reads by #{Mistake.list(reads)}",
          help: Mistake.near(opts[:read], reads)
        ),
      opts[:instant] && action.type not in [:update, :destroy] &&
        new.("`instant:` of #{what} has nothing to show at once",
          word: :instant,
          note: "it is for an update or a destroy, #{inspect(name)} is a #{action.type} action"
        ),
      opts[:async] && opts[:once] &&
        new.("`async: true` and `once: true` of #{what} do not go together",
          word: :async,
          note: "an act that is repeated must be answered in order",
          help: "keep one of them"
        ),
      opts[:async] && opts[:then] &&
        new.("`async: true` and `then:` of #{what} do not go together",
          word: :then,
          note: "a task has no socket to change",
          help: "the page does it with the answer, or take `async: true` out"
        ),
      # a repeat gets the answer back from JSON, with other keys than the first had
      opts[:once] && opts[:then] &&
        new.("`once: true` and `then:` of #{what} do not go together",
          word: :then,
          note: "a repeated call is answered without the action, `then:` would not run",
          help: "`useScreen(screen, props, { #{act.name}: data => ... })` runs on the page"
        ),
      # the files are those of the LiveView, a repeat finds them gone
      opts[:files] && (opts[:async] || opts[:once]) &&
        new.("`files:` of #{what} does not go together with `async: true` or `once: true`",
          word: :files,
          note: "a picked file lives as long as the call"
        ),
      opts[:once] && Ash.Resource.Change.AfterTransaction in changes &&
        new.(Act.once_hook(act),
          word: :once,
          note: "the hook would run before the mark of `once` is committed",
          help: "take `once: true` out, or start the work by an Oban job in the transaction"
        )
    ]
    |> Enum.filter(& &1)
  end

  ## what is the same for all

  defp options(at, what, opts, known) do
    for {key, _} <- opts, key not in known do
      Mistake.new(at, "#{what} has an unknown option #{inspect(key)}",
        word: key,
        note: "the options: #{Mistake.list(known)}",
        help: Mistake.near(key, known)
      )
    end
  end

  defp functions(at, what, opts, run? \\ false) do
    for {key, value} <- opts,
        {arities, takes} <- [@functions[if(run? and key == :show, do: :shown, else: key)]],
        value != nil,
        not Enum.any?(arities, &is_function(value, &1)) do
      Mistake.new(at, "`#{key}:` of #{what} is #{shape(value)}",
        word: key,
        help: "it is a function #{takes}"
      )
    end
  end

  defp typescript(at, what, opts, key) do
    case opts[key] do
      nil ->
        []

      {:ts, type, from} when is_binary(type) and (is_binary(from) or is_nil(from)) ->
        []

      {type, constraints} when key == :returns and type != :ts and is_list(constraints) ->
        []

      other ->
        [
          Mistake.new(at, "`#{key}:` of #{what} is no type: #{inspect(other)}",
            word: key,
            help: [
              "{:ts, \"Row[]\", \"@/lib/rows\"}: a type of the page and the module it is in",
              if(key == :returns, do: "{:string, allow_nil?: true}: a type of Ash")
            ]
          )
        ]
    end
  end

  defp shape(f) when is_function(f),
    do: "a function of #{f |> Function.info(:arity) |> elem(1)} arguments"

  defp shape(other), do: "#{inspect(other, limit: 5)}, not a function"

  defp resource?(module), do: Code.ensure_loaded?(module) and Info.resource?(module)

  # mostly a missing alias: the application has one module that ends so
  defp not_resource(at, what, module) do
    loaded? = Code.ensure_loaded?(module)

    Mistake.new(
      at,
      "#{what} #{inspect(module)}, " <>
        if(loaded?, do: "which is no Ash resource", else: "there is no such module"),
      word: module,
      help:
        if(not loaded?,
          do:
            for(
              found <- same_end(module),
              do: "alias #{inspect(found)}"
            )
        )
    )
  end

  defp same_end(module) do
    last = module |> inspect() |> String.split(".") |> List.last()

    if Code.ensure_loaded?(Mix.Project) and Mix.Project.get() != nil do
      for path <- Path.wildcard(Path.join(Mix.Project.compile_path(), "Elixir.*.#{last}.beam")),
          found = path |> Path.basename(".beam") |> String.to_atom(),
          resource?(found),
          do: found
    else
      []
    end
  end
end
