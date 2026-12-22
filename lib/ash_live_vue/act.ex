defmodule AshLiveVue.Act do
  @moduledoc false
  # One call of the page: its input -> the Ash action -> `%{ok: true, data: _}` or a refusal.

  alias AshLiveVue.{Once, Type}

  defstruct [:name, :resource, :action, opts: []]

  def run(act, input, assigns, once \\ nil) do
    work = fn ->
      with {:ok, input} <- input(act, input),
           {:ok, result} <- call(act, add(act, input, assigns), assigns[:current_user]),
           {:ok, shown} <- show(act, result, assigns) do
        {:ok, answer(act, shown)}
      end
    end

    if once do
      Once.run(act.resource, owner(assigns), once, work, &refusal(act, &1))
    else
      case work.() do
        {:ok, data} -> %{ok: true, data: data}
        {:error, error} -> refusal(act, error)
      end
    end
  end

  def owner(%{current_user: %{id: id}}), do: id
  def owner(_assigns), do: nil

  def refusal(act, error) do
    refused = act.opts[:refused] || "forbidden"

    text =
      case {said(error), AshLiveVue.config(:error)} do
        {text, _} when text != nil -> text
        {nil, nil} -> error |> Ash.Error.to_error_class() |> Exception.message()
        {nil, {m, f}} -> apply(m, f, [error, refused])
      end

    %{ok: false, code: code(error), error: text}
  end

  # the words of a refusal as written: its message has Ash's bread crumbs around them
  defp said(%AshLiveVue.Refusal{text: text}), do: text
  defp said(%{errors: errors}) when is_list(errors), do: Enum.find_value(errors, &said/1)
  defp said(_error), do: nil

  defp code(%{code: code}) when is_atom(code) and code != nil, do: to_string(code)
  defp code(%Ash.Error.Unknown.UnknownError{error: error}), do: code(error)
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
        {:ok, Map.new(given, fn {k, v} -> {known[k], v} end)}

      [unknown | _] ->
        {:error,
         Ash.Error.Invalid.NoSuchInput.exception(
           resource: act.resource,
           action: act.action,
           input: unknown,
           inputs: Map.values(known)
         )}
    end
  end

  defp add(act, input, assigns),
    do: if(f = act.opts[:add], do: Map.merge(input, f.(assigns)), else: input)

  ## call

  defp call(act, input, actor) do
    %{resource: resource, action: name} = act
    # `:add` may fill in an argument with `public?: false`; the page cannot (`inputs/1`)
    private = for a <- action(act).arguments, not a.public?, do: a.name
    {private, input} = Map.split(input, private)
    opts = [actor: actor] ++ if(private == %{}, do: [], else: [private_arguments: private])

    case action(act).type do
      :create ->
        resource |> Ash.Changeset.for_create(name, input, opts) |> Ash.create()

      :update ->
        with {:ok, record, input} <- record(act, input, opts),
             do: record |> Ash.Changeset.for_update(name, input, opts) |> Ash.update()

      :destroy ->
        with {:ok, record, input} <- record(act, input, opts),
             changeset = Ash.Changeset.for_destroy(record, name, input, opts),
             {:ok, gone} <- Ash.destroy(changeset, return_destroyed?: true),
             # what is gone is told only when the screen asks for it
             do: {:ok, if(act.opts[:show], do: gone)}

      :read ->
        resource |> Ash.Query.for_read(name, input, opts) |> Ash.read()

      :action ->
        with :ok <- resource |> Ash.ActionInput.for_action(name, input, opts) |> Ash.run_action(),
             do: {:ok, nil}
    end
  end

  defp record(act, input, opts) do
    {id, input} = Map.pop(input, :id)
    opts = Keyword.take(opts, [:actor]) ++ if(read = act.opts[:read], do: [action: read], else: [])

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
