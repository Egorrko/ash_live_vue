defmodule AshLiveVue.PartsTest do
  @moduledoc "An answer that comes in parts (`run`) and a file (`upload`)."
  use Demo.Case, async: true

  import AshLiveVue.Test, only: [act: 2, act: 3, cancel: 2, stop: 2, stop: 3]

  alias AshLiveVue.Run

  defmodule Domain do
    @moduledoc false
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      allow_unregistered? true
    end
  end

  defmodule Files do
    @moduledoc false
    use Ash.Resource, domain: Domain, authorizers: [Ash.Policy.Authorizer]

    policies do
      policy always() do
        authorize_if always()
      end
    end

    actions do
      action :read_file, :string do
        argument :fail, :boolean, default: false
        argument :doc, :file, public?: false, allow_nil?: false

        run(fn %{arguments: %{doc: file, fail: fail}}, _ ->
          {:ok, path} = Ash.Type.File.path(file)
          {:ok, name} = Ash.Type.File.filename(file)
          if fail, do: {:error, "no"}, else: {:ok, name <> ": " <> File.read!(path)}
        end)
      end

      action :maybe, :string do
        argument :doc, :file, public?: false
        run fn input, _ -> {:ok, inspect(Map.has_key?(input.arguments, :doc))} end
      end

      action :open, :string do
        argument :doc, :file
        run fn _, _ -> {:ok, "opened"} end
      end

      action :ask, :map do
        argument :key, :string, allow_nil?: false
        run fn input, _ -> {:ok, %{key: input.arguments.key, handle: self()}} end
      end
    end
  end

  defmodule Runner do
    @moduledoc false
    @behaviour AshLiveVue.Run
    def event({:part_run, id, event}), do: {id, event}
    def event(_), do: nil
    def release(id), do: send(:persistent_term.get({__MODULE__, id}), {:released, id})
  end

  defmodule Screen do
    @moduledoc false
    use Phoenix.LiveView
    use AshLiveVue

    run :text, runner: Runner, stop: true
    run :list, runner: Runner, part: &__MODULE__.add/2
    run :tiles, runner: Runner, ask: &__MODULE__.tiles/3
    upload(:doc, accept: ~w(.txt), max_file_size: 100)

    act :ask, Files, :ask,
      show: fn m, _ -> m.key end,
      returns: {Ash.Type.String, []},
      then: &__MODULE__.asked/3

    act :read_file, Files, :read_file, files: [:doc]
    act :maybe, Files, :maybe, files: [:doc]

    def mount(_, _, socket), do: {:ok, AshLiveVue.load(assign(socket, current_user: nil))}

    # what the page asks for: entries, one again, a refusal in words
    def tiles(_socket, _keys, %{"boom" => true}), do: raise("postgres://root:hunter2@db/prod")
    def tiles(_socket, _keys, %{"page" => _}), do: {:error, "no such page"}

    def tiles(socket, keys, options),
      do: Run.start(socket, :tiles, for(k <- keys, do: {k, {:ok, k}, options["note"]}))

    def add(nil, part), do: [part]
    def add(list, part), do: list ++ [part]

    # the raw answer of the action, which the page does not get
    def asked(key, socket, %{handle: handle}) when is_pid(handle) do
      socket
      |> Run.start(:text, [{key, {:ok, key}, nil}])
      |> Run.start(:list, [{key, {:ok, key}, nil}])
    end

    def render(assigns),
      do: ~H"""
      <AshLiveVue.Upload.input upload={@uploads.doc} />
      <p>{inspect(@uploads.doc.entries |> Enum.map(&{&1.client_name, &1.progress}))}</p>
      """
  end

  setup %{conn: conn} do
    {:ok, view, _} = live_isolated(conn, Screen)
    %{view: view, key: "k#{System.unique_integer([:positive])}"}
  end

  defp entry(view, run, key), do: :sys.get_state(view.pid).socket.assigns[run][key]
  defp say(view, key, event), do: send(view.pid, {:part_run, key, event})

  defp ask(view, key) do
    :persistent_term.put({Runner, key}, self())
    assert %{ok: true, data: ^key} = reply = act(view, :ask, %{key: key})
    refute Map.has_key?(reply, :result)
  end

  defp pick(view, content, name \\ "a.txt"),
    do:
      file_input(view, "#upload-doc", :doc, [%{name: name, content: content, type: "text/plain"}])

  describe "run: parts" do
    test "a text grows, the own :part of a run puts parts together, the whole takes their place",
         %{view: view, key: key} do
      ask(view, key)
      assert %{status: "running", value: nil} = entry(view, :text, key)
      say(view, key, {:part, "one "})
      say(view, key, {:part, "two"})
      assert %{status: "running", value: "one two"} = entry(view, :text, key)
      assert %{value: ["one ", "two"]} = entry(view, :list, key)
      say(view, key, {:done, "whole"})
      assert %{status: "succeeded", value: "whole"} = entry(view, :text, key)
    end

    test "a failure leaves what has come", %{view: view, key: key} do
      ask(view, key)
      say(view, key, {:part, "half"})
      say(view, key, {:failed, "broke"})
      assert %{status: "failed", value: "half", error: "broke"} = entry(view, :text, key)
    end

    test "a stop from the page: the text stays, later parts are not heard", %{
      view: view,
      key: key
    } do
      other = key <> "b"
      ask(view, key)
      ask(view, other)
      say(view, key, {:part, "half"})
      assert %{ok: true} = stop(view, :text, key)
      say(view, key, {:part, " late"})
      assert %{status: "cancelled", value: "half"} = entry(view, :text, key)
      assert %{status: "running"} = entry(view, :text, other)

      # another run of the screen still waits for the same id
      assert %{value: ["half", " late"]} = entry(view, :list, key)
      refute_received {:released, ^key}
      assert %{ok: true} = stop(view, :text)
      assert %{status: "cancelled"} = entry(view, :text, other)
    end

    test "a run without stop: true is not the page's to stop", %{view: view, key: key} do
      ask(view, key)
      assert %{ok: false, code: "forbidden"} = stop(view, :list, key)
      assert %{status: "running"} = entry(view, :list, key)
    end

    test "the page asks for entries, with options; what comes is in the run", %{
      view: view,
      key: key
    } do
      :persistent_term.put({Runner, key}, self())
      assert %{ok: true} = AshLiveVue.Test.ask(view, :tiles, [key, key], %{"note" => "again"})
      assert %{status: "running", info: "again"} = entry(view, :tiles, key)
      say(view, key, {:done, 7})
      assert %{status: "succeeded", value: 7} = entry(view, :tiles, key)
    end

    test "an ask refused in words, one that raises, and a run without :ask", %{
      view: view,
      key: key
    } do
      assert %{ok: false, error: "no such page"} =
               AshLiveVue.Test.ask(view, :tiles, [key], %{"page" => 2})

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert %{ok: false, error: error} =
                   AshLiveVue.Test.ask(view, :tiles, [key], %{"boom" => true})

          refute error =~ "hunter2"
        end)

      assert log =~ "ask of run :tiles raised"
      assert %{ok: false, code: "forbidden"} = AshLiveVue.Test.ask(view, :list, [key])
      assert entry(view, :tiles, key) == nil
      assert entry(view, :list, key) == nil
    end

    test "crooked payloads: the screen lives", %{view: view, key: key} do
      ask(view, key)

      for payload <- [
            %{"part" => "text"},
            %{"part" => "text", "stop" => %{}},
            %{"part" => "tiles", "ask" => key},
            %{"part" => "tiles", "ask" => [1]},
            %{"part" => "tiles", "ask" => [%{}], "with" => %{}},
            %{"part" => "tiles", "ask" => [key], "with" => "x"},
            %{"part" => "doc", "cancel" => nil},
            %{"part" => "doc", "cancel" => "nobody"},
            %{"part" => "nothing", "stop" => true},
            %{"part" => 1, "cancel" => true}
          ] do
        render_hook(view, "ash", payload)
        assert_reply(view, %{ok: _})
      end

      assert %{status: "running"} = entry(view, :text, key)
    end
  end

  describe "upload" do
    test "the act gets the file once it is whole, then it is off the screen", %{view: view} do
      file = pick(view, "hello")
      assert %{ok: false} = act(view, :read_file)
      assert render_upload(file, "a.txt", 40) =~ "40"
      assert %{ok: false} = act(view, :read_file)
      assert render_upload(file, "a.txt", 60) =~ "100"
      assert %{ok: true, data: "a.txt: hello"} = act(view, :read_file)
      gone(view)
    end

    test "a refused act leaves the file for another try", %{view: view} do
      render_upload(pick(view, "hello"), "a.txt")
      assert %{ok: false} = act(view, :read_file, %{fail: true})
      assert render(view) =~ "a.txt"
      assert %{ok: true, data: "a.txt: hello"} = act(view, :read_file)
    end

    test "a cancel takes off a file on its way and a whole one", %{view: view} do
      file = pick(view, "hello")
      render_upload(file, "a.txt", 40)
      assert %{ok: true} = cancel(view, :doc)
      gone(view)

      render_upload(pick(view, "again"), "a.txt")
      assert %{ok: true} = cancel(view, :doc)
      gone(view)
      assert %{ok: false} = act(view, :read_file)
    end

    test "an argument that may be nil: no file, no refusal", %{view: view} do
      assert %{ok: true, data: "false"} = act(view, :maybe)
    end

    test "the page cannot name a path", %{view: view} do
      # no file is picked: that is said first
      assert %{ok: false, code: "invalid"} = act(view, :read_file, %{doc: "/etc/passwd"})

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert %{ok: false, code: "no_act"} = act(view, :maybe, %{doc: "/etc/passwd"})
        end)

      assert log =~ "the action takes it, but not from a page"
    end

    test "a path from the page is refused at the build, async and once with a file too" do
      check = fn action, opts ->
        act = %{Screen.__ash_act__("read_file") | action: action, opts: [files: [:doc]] ++ opts}
        for %{title: title} <- AshLiveVue.Check.act(act), do: title
      end

      assert check.(:maybe, []) == []
      assert [path] = check.(:open, [])
      assert path =~ "the page could name a path in :doc"
      assert [async] = check.(:maybe, async: true)
      assert async =~ "`files:`"
      assert [once] = check.(:maybe, once: true)
      assert once =~ "`files:`"
    end
  end

  defp gone(view, left \\ 50) do
    cond do
      not (render(view) =~ "a.txt") -> :ok
      left == 0 -> flunk("the file is still there")
      true -> Process.sleep(20) && gone(view, left - 1)
    end
  end
end
