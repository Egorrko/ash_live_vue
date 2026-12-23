defmodule AshLiveVue.Act do
  @moduledoc false
  # One call of the page: its input -> the Ash action -> `%{ok: true, data: _}` or a refusal.

  require Logger

  alias AshLiveVue.{Mistake, NoAct, Once, Type}

  # `at`: where the screen declares it, `{file, line}`
  defstruct [:name, :resource, :action, :at, opts: []]

  def run(act, input, assigns, once \\ nil) do
    work = fn ->
      with {:ok, input} <- input(act, input),
           {:ok, input} <- add(act, input, assigns),
           {:ok, result} <- call(act, input, actor(act, assigns), once),
           {:ok, shown} <- show(act, result, assigns) do
        {:ok, answer(act, shown), result}
      end
    end

    if once do
      saved = fn -> with {:ok, data, _result} <- work.(), do: {:ok, data} end
      Once.run(act.resource, owner(assigns), once, saved, &refusal(act, &1))
    else
      case work.() do
        {:ok, data, result} -> reply(act, data, result)
        {:error, error} -> refusal(act, error)
      end
    end
  rescue
    error ->
      Logger.error(
        "#{named(act)} raised: " <> Exception.format(:error, error, __STACKTRACE__),
        crash_reason: {error, __STACKTRACE__}
      )

      refusal(act, unknown())
  end

  # what the action gave is for a `:then` that asks for it; the LiveView takes it off the reply
  defp reply(%{opts: opts}, data, result) do
    if is_function(opts[:then], 3),
      do: %{ok: true, data: data, result: result},
      else: %{ok: true, data: data}
  end

  @doc "The socket after `:then`. It runs after the commit: its failure is no refusal of the act."
  def then(%{opts: opts} = act, data, result, socket) do
    case opts[:then] do
      nil -> socket
      f when is_function(f, 3) -> f.(data, socket, result)
      f -> f.(data, socket)
    end
  rescue
    error ->
      Logger.error(
        ":then of #{named(act)} raised: " <>
          Exception.format(:error, error, __STACKTRACE__),
        crash_reason: {error, __STACKTRACE__}
      )

      socket
  end

  defp named(act), do: "act #{inspect(act.name)} (#{Mistake.place(act.at)})"

  # who calls: the signed-in user, or whom the screen names
  defp actor(%{opts: opts}, assigns),
    do: if(f = opts[:actor], do: f.(assigns), else: assigns[:current_user])

  @doc "An error that says nothing of its cause."
  def unknown, do: Ash.Error.Unknown.exception(errors: [])

  def owner(%{current_user: %{id: id}}), do: id
  def owner(_assigns), do: nil

  def refusal(act, error) do
    refused = act.opts[:refused] || "forbidden"

    {text, field} =
      case {said(error), AshLiveVue.config(:error)} do
        {text, _} when text != nil -> {text, field(act, error)}
        {nil, nil} -> {words(error, refused), field(act, error)}
        {nil, {m, f}} -> m |> apply(f, [error, refused]) |> with_field(act, error)
      end

    why(act, error)
    reply = %{ok: false, code: code(error), error: text}
    if field, do: Map.put(reply, :field, field), else: reply
  end

  # "forbidden" says nothing to the one who writes the policy: which check refused
  defp why(%{resource: _} = act, error) do
    with %Ash.Error.Forbidden.Policy{} = refused <- policy(error) do
      Logger.debug(fn ->
        "#{named(act)} is refused by a policy:\n" <>
          Ash.Error.Forbidden.Policy.report(refused, help_text?: false)
      end)
    end
  end

  defp why(_act, _error), do: nil

  defp policy(%Ash.Error.Forbidden.Policy{} = error), do: error
  defp policy(%{errors: errors}) when is_list(errors), do: Enum.find_value(errors, &policy/1)
  defp policy(_error), do: nil

  # the application knows the field of an error of its own
  defp with_field({text, field}, _act, _error), do: {text, field && camel(field)}
  defp with_field(text, act, error), do: {text, field(act, error)}

  # the input of the page that the error is about: a hidden one is none of its business
  defp field(%{resource: _} = act, error) do
    names = for i <- inputs(act), do: i.name
    if found = error |> about() |> Enum.find(&(&1 in names)), do: camel(found)
  end

  defp field(_act, _error), do: nil

  defp about(%{errors: errors}) when is_list(errors), do: Enum.flat_map(errors, &about/1)

  defp about(%{} = error) do
    List.wrap(Map.get(error, :path)) ++
      List.wrap(Map.get(error, :field) || Map.get(error, :argument)) ++
      List.wrap(Map.get(error, :fields))
  end

  defp about(_error), do: []

  @doc """
  The text of an error where the application gives none (`config :ash_live_vue, error:`): what a
  person may correct, never the cause of a failure, which is for the log.
  """
  def words(text, _refused) when is_binary(text), do: text
  def words(%NoAct{} = error, _refused), do: Exception.message(error)
  def words(%AshLiveVue.NoFile{} = error, _refused), do: Exception.message(error)
  def words(%Ash.Error.Forbidden{}, refused), do: refused

  def words(%Ash.Error.Invalid{errors: [_ | _] = errors}, _refused) do
    if Enum.any?(errors, &is_struct(&1, Ash.Error.Query.NotFound)),
      do: "It is no longer there.",
      else: Enum.map_join(errors, "; ", &plain/1)
  end

  def words(%Ash.Error.Unknown{}, _refused), do: "Something went wrong. Try again."

  def words(error, refused) when is_exception(error),
    do: error |> Ash.Error.to_error_class() |> words(refused)

  def words(_error, _refused), do: "Something went wrong. Try again."

  # the rule alone: the field goes beside it, and what a person wrote needs no repeating
  defp plain(%kind{message: message} = error)
       when is_binary(message) and
              kind in [
                Ash.Error.Changes.InvalidAttribute,
                Ash.Error.Changes.InvalidArgument,
                Ash.Error.Changes.InvalidChanges,
                Ash.Error.Action.InvalidArgument,
                Ash.Error.Query.InvalidArgument
              ] do
    error
    |> Map.get(:vars)
    |> List.wrap()
    |> Enum.reduce(message, fn {name, value}, text ->
      String.replace(text, "%{#{name}}", if(is_binary(value), do: value, else: inspect(value)))
    end)
  end

  # without the bread crumbs, which name the modules of the application
  defp plain(error), do: error |> Map.replace(:bread_crumbs, []) |> Exception.message()

  # the words of a refusal as written: its message has Ash's bread crumbs around them
  defp said(%AshLiveVue.Refusal{text: text}), do: text
  defp said(%{errors: errors}) when is_list(errors), do: Enum.find_value(errors, &said/1)
  defp said(_error), do: nil

  defp code(%{code: code}) when is_atom(code) and code != nil, do: to_string(code)
  defp code(%Ash.Error.Unknown.UnknownError{error: error}), do: code(error)
  defp code(%NoAct{}), do: "no_act"
  defp code(%Ash.Error.Forbidden{}), do: "forbidden"
  defp code(%Ash.Error.Query.NotFound{}), do: "gone"
  defp code(%{errors: [error | _]}), do: code(error)
  defp code(_error), do: "invalid"

  ## input

  @doc "The inputs of the action that the page may send."
  def inputs(%{resource: resource} = act) do
    action = action(act)

    accepted =
      for name <- Map.get(action, :accept) || [], do: Ash.Resource.Info.attribute(resource, name)

    hidden = act.opts[:hide] || []
    for i <- accepted ++ action.arguments, i.public?, i.name not in hidden, do: i
  end

  def action(%{resource: resource, action: name}) do
    Ash.Resource.Info.action(resource, name) ||
      raise ArgumentError, "no action #{inspect(name)} in #{inspect(resource)}"
  end

  def record?(act), do: action(act).type in [:update, :destroy]

  defp input(act, given) do
    known = Map.new(inputs(act), &{camel(&1.name), &1.name})
    known = if record?(act), do: Map.put(known, "id", :id), else: known

    case Map.keys(given) -- Map.keys(known) do
      [] ->
        # a map would find a record by another field
        if record?(act) and not (is_binary(given["id"]) or is_integer(given["id"])),
          do:
            stray(
              act,
              "the page calls act #{inspect(act.name)} with the id as #{Mistake.kind(given["id"])}"
            ),
          else: {:ok, Map.new(given, fn {k, v} -> {known[k], v} end)}

      [unknown | _] ->
        stray(act, "the page sends #{Mistake.given(unknown)} to act #{inspect(act.name)}",
          note: "it takes #{Mistake.list(Map.keys(known))}",
          help: hidden(act, unknown) || Mistake.near(unknown, Map.keys(known))
        )
    end
  end

  # a page of another version, or a mistake in this one: the person reloads it, the log says what
  defp stray(act, title, opts \\ []) do
    Mistake.warn(Mistake.new(act.at, title, [word: act.name] ++ opts))
    {:error, %NoAct{}}
  end

  defp hidden(act, unknown) do
    all = inputs(%{act | opts: Keyword.delete(act.opts, :hide)}) ++ action(act).arguments

    if Enum.any?(all, &(camel(&1.name) == unknown)),
      do: "the action takes it, but not from a page: it is in `hide:` or `public?: false`"
  end

  # nil: the screen has nothing to act on, its document is gone
  defp add(%{opts: opts} = act, input, assigns) do
    more = if f = opts[:add], do: f.(assigns), else: %{}

    if more,
      do: {:ok, Map.merge(input, more)},
      else: {:error, Ash.Error.Query.NotFound.exception(resource: act.resource)}
  end

  ## call

  defp call(act, input, actor, once) do
    %{resource: resource, action: name} = act
    # `:add` may fill in an argument with `public?: false`; the page cannot (`inputs/1`)
    private = for a <- action(act).arguments, not a.public?, do: a.name
    {private, input} = Map.split(input, private)
    opts = [actor: actor] ++ if(private == %{}, do: [], else: [private_arguments: private])

    case action(act).type do
      :create ->
        resource
        |> Ash.Changeset.for_create(name, input, opts)
        |> hooks!(act, once)
        |> Ash.create()

      :update ->
        with {:ok, record, input} <- record(act, input, opts),
             do:
               record
               |> Ash.Changeset.for_update(name, input, opts)
               |> hooks!(act, once)
               |> Ash.update()

      :destroy ->
        with {:ok, record, input} <- record(act, input, opts),
             changeset =
               record |> Ash.Changeset.for_destroy(name, input, opts) |> hooks!(act, once),
             {:ok, gone} <- Ash.destroy(changeset, return_destroyed?: true),
             # what is gone is told only when the screen asks for it
             do: {:ok, if(act.opts[:show], do: gone)}

      :read ->
        resource |> Ash.Query.for_read(name, input, opts) |> Ash.read()

      :action ->
        with :ok <-
               resource
               |> Ash.ActionInput.for_action(name, input, opts)
               |> hooks!(act, once)
               |> Ash.run_action(),
             do: {:ok, nil}
    end
  end

  @doc false
  def once_hook(act) do
    "act #{inspect(act.name)} is `once: true`, but #{inspect(act.resource)}.#{act.action} has an after_transaction hook"
  end

  # hooks that a change adds are known only now (`AshLiveVue.Check` sees the declared ones)
  defp hooks!(%{after_transaction: [_ | _]}, act, once) when once != nil,
    do: raise(ArgumentError, once_hook(act))

  defp hooks!(changeset, _act, _once), do: changeset

  defp record(act, input, opts) do
    {id, input} = Map.pop(input, :id)

    opts =
      Keyword.take(opts, [:actor]) ++ if(read = act.opts[:read], do: [action: read], else: [])

    with {:ok, record} <- Ash.get(act.resource, id, opts),
         do: {:ok, record, input}
  end

  ## answer

  @doc "What the page gets: `{type, constraints}`, `{:ts, type, from}`, :id or nil."
  def returns(act) do
    action = action(act)

    cond do
      act.opts[:returns] -> act.opts[:returns]
      action.type in [:create, :update] -> :id
      action.type == :action and action.returns != nil -> {action.returns, action.constraints}
      true -> nil
    end
  end

  @doc "Whether the answer may be nil: as the act or its generic action says."
  def empty?(act) do
    case act.opts[:returns] do
      {_type, constraints} -> constraints[:allow_nil?] == true
      nil -> Map.get(action(act), :allow_nil?) == true
      _ -> false
    end
  end

  defp show(act, result, assigns) do
    case if(f = act.opts[:show], do: f.(result, assigns), else: result) do
      {:error, error} -> {:error, error}
      shown -> {:ok, shown}
    end
  end

  defp answer(act, result) do
    case returns(act) do
      nil -> nil
      :id -> %{"id" => result.id}
      {:ts, _type, _from} -> result
      {type, constraints} -> Type.encode(result, type, constraints)
    end
  end

  def camel(name) do
    [first | rest] = name |> to_string() |> String.trim_trailing("?") |> String.split("_")
    Enum.join([first | Enum.map(rest, &String.capitalize/1)])
  end
end
