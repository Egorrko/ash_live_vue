defmodule AshLiveVue.RightsTableTest do
  @moduledoc "Who may call which act, against a committed file (AshLiveVue.Rights)."
  # RIGHTS is one for the system
  use Demo.Case, async: false

  import ExUnit.{CaptureIO, CaptureLog}

  alias AshLiveVue.{Notifier, Rights}

  @moduletag :tmp_dir

  defmodule Paper do
    @moduledoc "Changed by an admin while it is open; a hidden one is seen by an admin alone."
    use Ash.Resource,
      domain: Demo.Loose,
      data_layer: AshPostgres.DataLayer,
      authorizers: [Ash.Policy.Authorizer],
      notifiers: [Notifier]

    postgres do
      table "teams"
      repo Demo.Repo
    end

    actions do
      default_accept [:name, :description]
      defaults [:read, :create, :update, :destroy]

      # as an action that asks another service, or reads in parallel
      update :wait do
        accept []
        require_atomic? false

        change fn changeset, _ ->
          count =
            Task.await(Task.async(fn -> Demo.Repo.aggregate("teams", :count) end), :infinity)

          Ash.Changeset.force_change_attribute(changeset, :name, "one of #{count}")
        end
      end

      action :find, :string do
        argument :name, :string, allow_nil?: false, public?: true

        run fn %{arguments: %{name: name}}, _ ->
          if name == "none",
            do: {:error, Ash.Error.Query.NotFound.exception(resource: __MODULE__)},
            else: {:ok, name}
        end
      end

      # written for an admin, whom its policy forgot to name
      action :count, :string, run: fn _, %{actor: %{admin: true}} -> {:ok, "1"} end

      action :import, :string do
        argument :file, :term, allow_nil?: false, public?: false
        run fn %{arguments: %{file: file}}, _ -> {:ok, file.filename} end
      end
    end

    policies do
      policy action_type(:read) do
        authorize_if actor_attribute_equals(:admin, true)
        authorize_if expr(description != "hidden")
      end

      policy action_type([:update, :destroy]) do
        forbid_if expr(description == "closed")
        authorize_if actor_attribute_equals(:admin, true)
      end

      policy action(:count) do
        authorize_if actor_present()
      end

      policy action([:create, :find, :import]) do
        authorize_if actor_attribute_equals(:admin, true)
      end
    end

    attributes do
      uuid_primary_key :id
      attribute :name, :string, public?: true, allow_nil?: false, constraints: [max_length: 40]
      attribute :description, :string, public?: true
    end
  end

  defmodule Mounted do
    @moduledoc false
    import Phoenix.Component, only: [assign: 2]

    def mount(_, session, socket) do
      person = session["person"]

      if session["breaks"] == person,
        do: breaks(session["how"], Phoenix.LiveView.connected?(socket))

      if person,
        do:
          {:ok,
           socket
           |> assign(current_user: Ash.get!(Person, person, authorize?: false))
           |> assign(paper: session["paper"])
           |> AshLiveVue.load()},
        else: {:ok, Phoenix.LiveView.redirect(socket, to: "/")}
    end

    defp breaks("at once", _), do: raise("the page is broken")
    defp breaks("connected", true), do: raise("the page is broken")
    defp breaks("later", true), do: send(self(), :break)

    defp breaks("404", _),
      do: raise(Phoenix.Router.NoRouteError, conn: %Plug.Conn{}, router: Demo)

    defp breaks(_, _), do: nil
  end

  defmodule Papers do
    use Phoenix.LiveView
    use AshLiveVue

    act :add, Paper, :create, hide: [:description]
    act :delete, Paper, :destroy

    defdelegate mount(params, session, socket), to: Mounted
    def handle_info(:break, _), do: raise("the page is broken")
    def render(assigns), do: ~H""
  end

  defmodule Desk do
    use Phoenix.LiveView
    use AshLiveVue

    act :find, Paper, :find
    act :note, Paper, :create, hide: [:description], add: &__MODULE__.paper/1
    act :import, Paper, :import, files: [:file]
    act :wait, Paper, :wait

    defdelegate mount(params, session, socket), to: Mounted
    def paper(%{paper: paper}), do: paper && %{description: paper}
    def render(assigns), do: ~H""
  end

  defmodule Counter do
    use Phoenix.LiveView
    use AshLiveVue

    act :count, Paper, :count

    defdelegate mount(params, session, socket), to: Mounted
    def render(assigns), do: ~H""
  end

  setup %{conn: conn, tmp_dir: dir} do
    [admin, other] = [person(admin: true), person()]
    [open, closed, hidden] = for text <- ~w(open closed hidden), do: paper(text)

    %{
      path: Path.join(dir, "rights.txt"),
      open: open.id,
      closed: closed.id,
      hidden: hidden.id,
      admin: admin,
      other: other,
      opts: [
        people: [admin: admin, other: other, nobody: nil],
        open: opening(conn, %{}),
        acts: %{
          Papers => [
            add: %{name: "x"},
            delete: [open: %{id: open.id}, closed: %{id: closed.id}, hidden: %{id: hidden.id}]
          ]
        }
      ]
    }
  end

  defp paper(text), do: Ash.create!(Paper, %{name: text, description: text}, authorize?: false)

  defp opening(conn, session) do
    fn screen, person ->
      live_isolated(conn, screen, session: Map.put(session, "person", person && person.id))
    end
  end

  defp update(path, opts) do
    System.put_env("RIGHTS", "update")
    capture_io(fn -> assert Rights.check!(path, opts) == :ok end)
  after
    System.delete_env("RIGHTS")
  end

  defp failed(path, opts) do
    assert_raise(ExUnit.AssertionError, fn -> Rights.check!(path, opts) end).message
  end

  defp acts(opts, acts), do: Keyword.put(opts, :acts, acts)

  @table """
  # Who may call which act (AshLiveVue.Rights), written by a test

  AshLiveVue.RightsTableTest.Papers
  admin    other    nobody
  yes      no       no page  add  Paper.create(name)
  yes      no       no page  delete, open  Paper.destroy(id)
  no       no       no page  delete, closed  Paper.destroy(id)
  yes      unseen   no page  delete, hidden  Paper.destroy(id)
  """

  test "the table is written on demand, and passes from then on", %{path: path, opts: opts} do
    assert failed(path, opts) =~ "+ yes      no       no page  add  Paper.create(name)"
    refute File.exists?(path)

    assert update(path, opts) =~ "+ yes      no       no page  add"
    assert File.read!(path) == @table
    assert Rights.check!(path, opts) == :ok
  end

  test "a right that is not in the file: its line, under the screen and the people", ctx do
    File.write!(ctx.path, String.replace(@table, "yes      unseen", "yes      no    "))

    assert failed(ctx.path, ctx.opts) =~ """
             AshLiveVue.RightsTableTest.Papers
             admin    other    nobody
           - yes      no       no page  delete, hidden  Paper.destroy(id)
           + yes      unseen   no page  delete, hidden  Paper.destroy(id)

           Is each line\
           """
  end

  test "a screen that is no longer tried is a change too", %{path: path, opts: opts} do
    File.write!(path, @table <> "\nGone.Screen\nadmin\nyes      x  Y.z()\n")
    text = failed(path, opts)
    assert text =~ "- Gone.Screen"
    refute text =~ "Papers"
  end

  test "all of it is taken back, and no screen hears of it", %{path: path, opts: opts} do
    test = self()

    # another process: a screen does not hear itself
    spawn_link(fn ->
      Notifier.subscribe(Paper)
      send(test, :listens)
      receive do: (message -> send(test, {:heard, message}))
    end)

    assert_receive :listens
    before = Ash.read!(Paper, authorize?: false) |> Enum.sort()
    update(path, opts)
    assert Ash.read!(Paper, authorize?: false) |> Enum.sort() == before
    refute_receive {:heard, _}
    assert Process.info(self(), :trap_exit) == {:trap_exit, false}
  end

  describe "nothing to act on, not found, a file, a task with queries" do
    defp desk(ctx, more \\ []) do
      file = %Plug.Upload{path: "/tmp/a.csv", filename: "a.csv"}

      acts = [
        find: [there: %{name: "a"}, missing: %{name: "none"}],
        note: %{name: "x"},
        import: %{file: file},
        wait: %{id: ctx.open}
      ]

      acts(ctx.opts, %{Desk => Keyword.merge(acts, more)})
    end

    test "each has its own word", ctx do
      opts = desk(ctx, find: fn who -> %{name: if(who == :admin, do: "a", else: "b")} end)
      # the admin alone has a paper open
      open = opts[:open]
      with_paper = opening(ctx.conn, %{"paper" => "p"})

      opts =
        Keyword.put(opts, :open, fn screen, person ->
          if person == ctx.admin, do: with_paper.(screen, person), else: open.(screen, person)
        end)

      update(ctx.path, opts)

      assert File.read!(ctx.path) =~ """
             yes      no       no page  find  Paper.find(name)
             yes      nothing  no page  note  Paper.create(name) add:
             yes      no       no page  import  Paper.import()
             yes      no       no page  wait  Paper.wait(id)
             """
    end

    test "an example that gets nobody as far as the rights", ctx do
      opts = ctx |> desk() |> Keyword.put(:people, admin: ctx.admin)
      text = failed(ctx.path, opts)
      assert text =~ "the example of act :find of #{inspect(Desk)} (missing) says nothing"
      assert text =~ "nobody gets through act :note of #{inspect(Desk)}"
      assert text =~ "admin: nothing"
      assert text =~ "gone     find, missing  Paper.find(name)"
    end
  end

  describe "the examples" do
    defp papers(opts, change), do: acts(opts, %{Papers => change.(opts[:acts][Papers])})

    test "an act without one: where it is, and what to write", %{path: path, opts: opts} do
      for none <- [&Keyword.delete(&1, :delete), &Keyword.put(&1, :delete, [])] do
        text = failed(path, papers(opts, none))
        assert text =~ ~r/act :delete of \S+Papers \(test\S+exs:\d+\) has no example/
        assert text =~ "delete: %{id: ...}"
        # the others are told
        assert text =~ "yes      no       no page  add"
      end

      assert failed(path, papers(opts, &Keyword.delete(&1, :add))) =~ "add: %{name: ...}"
      refute File.exists?(path)
    end

    test "one of an act that is not there, one given twice", %{path: path, opts: opts} do
      text = failed(path, papers(opts, &(&1 ++ [delet: %{}, add: %{name: "y"}])))
      assert text =~ "has no act :delet: take its example away, or did you mean :delete?"
      assert text =~ "act :add of #{inspect(Papers)} is given twice"
    end

    test "one refused for another reason than the rights", ctx do
      wrong = fn delete, add -> papers(ctx.opts, fn _ -> [delete: delete, add: add] end) end

      capture_log(fn ->
        text = failed(ctx.path, wrong.(%{id: Ash.UUID.generate()}, %{nam: "x"}))
        assert text =~ "admin: there is no record with this id; other: there is no record"
        assert text =~ "admin: the page may send only name; other:"
      end)

      long = String.duplicate("x", 41)
      text = failed(ctx.path, wrong.(%{id: ctx.open}, %{name: long}))
      assert text =~ ~s(act :add of #{inspect(Papers)} says nothing of the rights)
      assert text =~ ~s(admin: refused as "invalid": length must be less than or equal to 40)
    end

    test "one that fails behind an open policy: that is asked", %{path: path, opts: opts} do
      capture_log(fn ->
        text = failed(path, acts(opts, %{Counter => [count: %{}]}))
        assert text =~ ~s(other: refused as "invalid": Something went wrong)
        assert text =~ "It is right for admin: does the policy let the others in"
      end)
    end

    test "one that nobody gets through", %{path: path, opts: opts} = ctx do
      text = failed(path, papers(opts, &Keyword.put(&1, :delete, %{id: ctx.closed})))
      assert text =~ "nobody gets through act :delete of #{inspect(Papers)}"
      assert text =~ "admin: no, other: no, nobody: no page"
    end

    test "with problems nothing is written", %{path: path, opts: opts} do
      System.put_env("RIGHTS", "update")
      failed(path, papers(opts, &Keyword.delete(&1, :add)))
      refute File.exists?(path)
    after
      System.delete_env("RIGHTS")
    end

    test "of a module that is no screen", %{path: path, opts: opts} do
      assert failed(path, acts(opts, %{Paper => [add: %{}]})) =~ "Paper is not a screen"
    end
  end

  describe "a screen that raises" do
    for how <- ["at once", "connected", "later"] do
      test "#{how}: who opened which, and the other lines", ctx do
        open = opening(ctx.conn, %{"breaks" => ctx.other.id, "how" => unquote(how)})

        capture_log(fn ->
          text = failed(ctx.path, Keyword.put(ctx.opts, :open, open))

          assert text =~
                   "other cannot open #{inspect(Papers)}: ** (RuntimeError) the page is broken"

          assert text =~ "rights_table_test.exs:"
          assert text =~ "yes      ?        no page  add  Paper.create(name)"
          assert text =~ "no       ?        no page  delete, closed"
          refute text =~ "nobody gets through"
        end)

        # the test itself goes on
        assert Process.info(self(), :trap_exit) == {:trap_exit, false}
        refute_received {:EXIT, _, _}
      end
    end

    test "later, and is dead before it is asked: what it died of is known", ctx do
      opened = opening(ctx.conn, %{"breaks" => ctx.other.id, "how" => "later"})

      open = fn screen, person ->
        with {:ok, view, _html} = page <- opened.(screen, person) do
          if person && person.id == ctx.other.id do
            ref = Process.monitor(view.pid)
            assert_receive {:DOWN, ^ref, :process, _pid, _why}, 5_000
          end

          page
        end
      end

      capture_log(fn ->
        assert failed(ctx.path, Keyword.put(ctx.opts, :open, open)) =~
                 "other cannot open #{inspect(Papers)}: ** (RuntimeError) the page is broken"
      end)
    end

    test "as not found: it has sent the person away", ctx do
      open = opening(ctx.conn, %{"breaks" => ctx.other.id, "how" => "404"})
      update(ctx.path, Keyword.put(ctx.opts, :open, open))
      assert File.read!(ctx.path) =~ "yes      no page  no page  add"
    end

    test "what is no answer of live/2", %{path: path, opts: opts} do
      text = failed(path, Keyword.put(opts, :open, fn _, _ -> :oops end))
      assert text =~ "admin cannot open #{inspect(Papers)}: open: gave :oops"
    end
  end

  test "without a database to take the acts back in: what to set", %{path: path, opts: opts} do
    Application.put_env(:ash_live_vue, :repo, nil)
    assert failed(path, opts) =~ "set `config :ash_live_vue, repo: MyApp.Repo`"
  after
    Application.put_env(:ash_live_vue, :repo, Demo.Repo)
  end
end
