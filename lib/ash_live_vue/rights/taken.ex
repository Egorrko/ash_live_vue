defmodule AshLiveVue.Rights.Taken do
  @moduledoc false
  # A page that is open while the right to it is taken away (`AshLiveVue.Rights.taken_away!/1`). What the
  # person still has a right to is not asked of the test: it is what a page opened anew gives them.

  alias AshLiveVue.{Act, Deaths, Fuzz, Rights}
  alias AshLiveVue.Fuzz.Step
  alias AshLiveVue.Rights.Seen
  alias Phoenix.LiveView.Debug

  # ms that a page has to hear of a change and to read its data
  @settle 5_000

  def problems(%{acts: screens} = given) do
    repo =
      AshLiveVue.config(:repo) || Rights.flunk("set `config :ash_live_vue, repo: MyApp.Repo`")

    Fuzz.sandboxed!(repo)

    for {screen, examples} <- Enum.sort_by(screens, &inspect(elem(&1, 0))),
        problem <- screen(screen, examples, given, repo),
        do: problem
  end

  def said(problems) do
    """
    a right taken away goes on in the page that was open:

    #{Enum.map_join(problems, "\n\n", &"  * #{&1}")}

    See "A right taken away from an open page" in AshLiveVue.Rights.
    """
  end

  defp screen(screen, examples, given, repo) do
    names = screen.__ash_screen__().acts
    still = given.still[screen] || []

    case Rights.given(screen, names, examples) ++ reasons(screen, names, still) do
      [] ->
        apart(repo, fn deaths ->
          all = %{screen: screen, given: given, known: given.known, repo: repo, deaths: deaths}
          opened(all, for(n <- names, not Keyword.has_key?(still, n), do: {n, examples[n]}))
        end)

      wrong ->
        wrong
    end
  end

  defp reasons(screen, names, still) do
    for {name, why} <- still, name not in names or not is_binary(why) or String.trim(why) == "" do
      "still: of #{inspect(screen)} takes its acts, each with the reason: #{inspect({name, why})}"
    end
  end

  # what is done here is undone, for the next screen and for the test
  defp apart(repo, fun) do
    result =
      Fuzz.apart(fn ->
        Fuzz.put_back(repo, fn ->
          try do
            {:ok, Deaths.watched(fun)}
          rescue
            error -> {:failed, error, __STACKTRACE__}
          end
        end)
      end)

    case result do
      {:ok, problems} -> problems
      {:failed, error, stack} -> reraise(error, stack)
    end
  end

  defp opened(%{screen: screen, given: given} = all, examples) do
    view = open!(all)
    had = seen(view, all)

    acts =
      for {name, example} <- examples,
          act = screen.__ash_act__(to_string(name)),
          {label, example} <- Rights.cases(example),
          do: {act, label, example, cell(act, example, view)}

    may = for {act, label, example, "yes"} <- acts, do: {act, label, example}

    cond do
      had == :untracked ->
        ["what #{inspect(screen)} shows is not known: config :live_vue, track_client_props: true"]

      wrong = Enum.find(acts, &match?({_, _, _, {:wrong, _}}, &1)) ->
        {act, label, _example, {:wrong, why}} = wrong
        ["the example of #{named(act, label)} says nothing of the right: #{why}"]

      may == [] and had == %{} ->
        [
          "nothing to lose on #{inspect(screen)}: the person can call none of its acts and sees none of " <>
            "records:. open: is for the one who has the right"
        ]

      true ->
        given.take.()
        rest(view, all)
        anew = anew(all)
        on_page = left_over(view, anew, all)

        acts =
          for {act, label, example} <- may,
              problem = press(act, label, example, view, anew, all),
              do: problem

        again(view, all)
        acts ++ shown(on_page, left_over(view, anew, all), screen)
    end
  end

  defp open!(all),
    do: Fuzz.open!(%{open: fn -> all.given.open.(all.screen) end, timeout: @settle})

  # the same page opened now: nil when the person is sent away
  defp anew(all) do
    case all.given.open.(all.screen) do
      {:ok, view, _html} -> if rest(view, all) == :ok, do: view
      _sent_away -> nil
    end
  catch
    kind, reason -> ended!(kind, reason, __STACKTRACE__, "opened anew", all)
  end

  # a page that ends with the right ends well; of anything else it may not die
  defp ended!(kind, reason, stack, how, all) do
    with false <- refused?(reason),
         {:raised, text} <- Rights.died(kind, reason, stack) do
      Rights.flunk("#{inspect(all.screen)}, #{how}, raised: #{text}")
    else
      _sent_away -> nil
    end
  end

  # a read that the person may not make any more, or that finds nothing for them
  defp refused?(%Ash.Error.Forbidden{}), do: true
  defp refused?(%Ash.Error.Query.NotFound{}), do: true
  defp refused?(%{errors: errors}) when is_list(errors), do: Enum.any?(errors, &refused?/1)
  defp refused?({reason, {_module, _fun, _args}}), do: refused?(reason)
  defp refused?({error, [_ | _]}), do: refused?(error)
  defp refused?(_reason), do: false

  ## the acts

  defp cell(act, example, view) do
    {:ok, %{assigns: assigns}} = Debug.socket(view.pid)
    Rights.cell(act, example, nil, nil, {:ok, %{assigns: assigns}})
  end

  # nil, or what is wrong
  defp press(act, label, example, view, anew, all) do
    {files, input} = example |> Rights.example(nil) |> Map.split(Rights.files(act))

    through? =
      alive?(view) and
        if files == %{},
          do: pressed?(act, input, view, all),
          # no page sends a file here: as far as the action
          else: cell(act, example, view) == "yes"

    if through? do
      "#{named(act, label)} is carried out after the right has been taken away. " <>
        if(anew && cell(act, example, anew) == "yes",
          do: "A page opened anew may too: does take: take it, does the policy ask for it?",
          else:
            "A page opened anew is refused: the actor is the person as they were at the mount, give " <>
              "the act `actor: &fresh_user/1`"
        )
    end
  end

  defp pressed?(act, input, view, all) do
    {:ok, socket} = Debug.socket(view.pid)

    Fuzz.put_back(all.repo, fn ->
      case Fuzz.press(view, %{payload: Step.call(act, input, socket)}, %{timeout: @settle}) do
        {:ok, %{"ok" => ok?}} -> ok?
        # only a success leads to another page, unless it is a hook that sends away
        :left -> act.opts[:then] != nil
        {:hung, why} -> Rights.flunk("#{named(act, nil)}: #{why}")
        _died_or_silent -> false
      end
    end)
  end

  defp named(%Act{} = act, nil), do: "act #{inspect(act.name)}"
  defp named(act, label), do: "act #{inspect(act.name)} (#{label})"

  ## what is shown

  # {name, path} -> the fields that are in the props there; of a page that is gone nothing
  defp seen(view, %{known: known}) do
    with true <- alive?(view),
         html when is_binary(html) <- Phoenix.LiveViewTest.render(view),
         props when is_list(props) <- Seen.props(html) do
      for {path, name, fields} <- Seen.sightings(props, known),
          name not in [nil, :empty, :unnamed],
          reduce: %{},
          do: (seen -> Map.update(seen, {name, path}, fields, &Enum.uniq(&1 ++ fields)))
    else
      :untracked -> :untracked
      _gone -> %{}
    end
  catch
    :exit, _gone -> %{}
  end

  # what the open page has and one opened anew does not
  defp left_over(view, anew, all) do
    now = if anew, do: seen(anew, all), else: %{}

    for {at, fields} <- seen(view, all),
        more = fields -- (now[at] || []),
        not is_map_key(now, at) or more != [],
        into: %{},
        do: {at, more}
  end

  defp shown(before, later, screen) do
    for {at, fields} <- later do
      "#{what(at, fields)} is on the open page of #{inspect(screen)} also when it has read all its data " <>
        "again, and not on one opened anew: the loader has the person as they were at the mount, or it is " <>
        "no `data` and nothing reads it again"
    end ++
      for {at, fields} <- before, not is_map_key(later, at) do
        "#{what(at, fields)} stays on the open page of #{inspect(screen)} until something else makes it " <>
          "read again: name in on: of the data the resource that gives the right, or tell of the change " <>
          "(AshLiveVue.changed/2)"
      end
  end

  defp what({name, path}, []), do: "#{name} (#{path})"
  defp what({name, path}, fields), do: "#{name} (#{path}  {#{Enum.join(fields, ", ")}})"

  ## the page at rest

  # as if each resource that its data names had changed
  defp again(%{module: screen} = view, all) do
    sources =
      for name <- screen.__ash_screen__().data,
          {_loader, opts} = screen.__ash_data__(name),
          source <- List.wrap(opts[:on]),
          uniq: true do
        if is_tuple(source), do: elem(source, 0), else: source
      end

    send(view.pid, {:ash_live_vue, :again, sources})
    rest(view, all)
  end

  # `:ok`, or `:gone`: the page was sent away. One that died of anything else fails the test
  defp rest(view, all), do: rest(view, all, System.monotonic_time(:millisecond) + @settle)

  defp rest(view, all, until) do
    %{timer: timer, stale: stale, busy: busy, tasks: tasks} =
      :sys.get_state(view.pid).socket.private.ash_live_vue

    cond do
      timer == nil and busy == %{} and tasks == 0 and MapSet.size(stale) == 0 ->
        Phoenix.LiveViewTest.render_async(view, @settle)
        if alive?(view), do: :ok, else: :gone

      System.monotonic_time(:millisecond) > until ->
        :ok

      true ->
        Process.sleep(10)
        rest(view, all, until)
    end
  catch
    :exit, reason ->
      why = with :error <- Deaths.of(all.deaths, view.pid), do: {:ok, reason}
      ended!(:exit, elem(why, 1), [], "after the right was taken away", all)
      :gone
  end

  defp alive?(view), do: Process.alive?(view.pid)
end
