defmodule AshLiveVue.OnceTest do
  @moduledoc "once: an act under one number is done one time."
  use Demo.Case, async: true

  alias AshLiveVue.{Act, Once}
  alias Ecto.Adapters.SQL.Sandbox

  defmodule Domain do
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      allow_unregistered? true
    end
  end

  # the teams table with a "letter" after the transaction
  defmodule Letter do
    use Ash.Resource, domain: Domain, data_layer: AshPostgres.DataLayer

    postgres do
      table "teams"
      repo Demo.Repo
    end

    actions do
      defaults [:read]

      create :create do
        accept [:name]

        change(
          after_transaction(fn _changeset, result, _context ->
            send(self(), {:letter, Demo.Repo.in_transaction?()})
            result
          end)
        )
      end
    end

    attributes do
      uuid_primary_key :id
      attribute :name, :string, public?: true
    end
  end

  defmodule Guarded do
    use Ash.Resource, domain: Domain, authorizers: [Ash.Policy.Authorizer]

    actions do
      create :create do
        change after_transaction(fn _changeset, result, _context -> result end)
      end
    end

    policies do
      policy always() do
        authorize_if always()
      end
    end

    attributes do
      uuid_primary_key :id
    end
  end

  defp mark(id, who), do: %{"id" => id, "left" => 60_000, "who" => who}
  defp refused(error), do: %{ok: false, code: "invalid", error: inspect(error)}
  defp name, do: "letter #{System.unique_integer([:positive])}"

  defp effect(owner),
    do:
      Repo.query!("INSERT INTO ash_once_marks (owner, id) VALUES ($1, gen_random_uuid())", [owner])

  defp effects(owner),
    do: Repo.query!("SELECT count(*) FROM ash_once_marks WHERE owner = $1", [owner]).rows

  defp clean(who),
    do: Repo.query!("DELETE FROM ash_once_marks WHERE owner = ANY($1)", [[who, "effect-" <> who]])

  test "real transactions with one number: done once" do
    [id, who] = [Ecto.UUID.generate(), Ecto.UUID.generate()]

    run = fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Once.run(
          Team,
          who,
          mark(id, who),
          fn ->
            effect("effect-" <> who)
            Process.sleep(300)
            {:ok, %{"n" => 1}}
          end,
          &refused/1
        )
      end)
    end

    replies = 1..4 |> Enum.map(fn _ -> Task.async(run) end) |> Task.await_many(20_000)
    count = Sandbox.unboxed_run(Repo, fn -> effects("effect-" <> who) end)
    Sandbox.unboxed_run(Repo, fn -> clean(who) end)
    assert Enum.uniq(replies) == [%{ok: true, data: %{"n" => 1}}]
    assert count == [[1]]
  end

  test "a process killed midway: the retry does it exactly once" do
    [id, who] = [Ecto.UUID.generate(), Ecto.UUID.generate()]
    test = self()

    work = fn pause ->
      fn ->
        effect("effect-" <> who)
        send(test, :inside)
        Process.sleep(pause)
        {:ok, 1}
      end
    end

    pid =
      spawn(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Once.run(Team, who, mark(id, who), work.(10_000), &refused/1)
        end)
      end)

    assert_receive :inside, 5_000
    Process.exit(pid, :kill)

    {reply, count} =
      Sandbox.unboxed_run(Repo, fn ->
        reply = Once.run(Team, who, mark(id, who), work.(0), &refused/1)
        count = effects("effect-" <> who)
        clean(who)
        {reply, count}
      end)

    assert %{ok: true, data: 1} = reply
    assert count == [[1]]
  end

  test "a repeated refusal still names its field" do
    id = Ecto.UUID.generate()
    refuse = fn _ -> %{ok: false, code: "invalid", error: "is required", field: "name"} end
    ask = fn -> Once.run(Team, "a", mark(id, "a"), fn -> {:error, :no_name} end, refuse) end
    assert %{field: "name"} = first = ask.()
    assert ask.() == first
  end

  test "another person's number and name: the first answer is not given out" do
    id = Ecto.UUID.generate()

    assert %{ok: true} =
             Once.run(Team, "a", mark(id, "a"), fn -> {:ok, "secret of a"} end, &refused/1)

    b = Once.run(Team, "b", mark(id, "b"), fn -> {:ok, "of b"} end, &refused/1)
    assert %{data: "of b"} = b
    forged = Once.run(Team, "b", mark(id, "a"), fn -> flunk("ran") end, &refused/1)
    assert %{ok: false} = forged
    refute inspect(forged) =~ "secret"
  end

  test "after_transaction without once runs after the commit, with once the act is refused" do
    act = %Act{name: :c, resource: Letter, action: :create}
    assert %{ok: true} = Act.run(act, %{"name" => name()}, %{current_user: %{id: "u"}})
    assert_received {:letter, false}

    id = Ecto.UUID.generate()
    n = name()
    assert %{ok: false} = Act.run(act, %{"name" => n}, %{current_user: %{id: "u"}}, mark(id, "u"))
    refute_received {:letter, _}
    assert %{rows: [[0]]} = Repo.query!("SELECT count(*) FROM teams WHERE name = $1", [n])
  end

  test "once with a declared after_transaction: a compile error" do
    act = %Act{name: :c, resource: Guarded, action: :create, opts: [once: true]}
    assert [%{title: title}] = AshLiveVue.Check.act(act)
    assert title =~ "after_transaction"
    assert AshLiveVue.Check.act(%{act | opts: []}) == []
  end

  test "once: no letter if the transaction rolled back (show refused)" do
    act = %Act{
      name: :c,
      resource: Letter,
      action: :create,
      opts: [show: fn _, _ -> {:error, "no"} end]
    }

    n = name()
    id = Ecto.UUID.generate()
    assert %{ok: false} = Act.run(act, %{"name" => n}, %{current_user: %{id: "u"}}, mark(id, "u"))
    assert %{rows: [[0]]} = Repo.query!("SELECT count(*) FROM teams WHERE name = $1", [n])
    refute_received {:letter, _}
  end

  test "a number that is not a uuid: a refusal, not an exception" do
    assert %{ok: false} = Once.run(Team, "s", mark("nope", "s"), fn -> {:ok, 1} end, &refused/1)
  end
end
