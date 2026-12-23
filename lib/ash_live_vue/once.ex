defmodule AshLiveVue.Once do
  @moduledoc """
  An act that the page repeats until it is answered is carried out once.

  The number of the act, its changes and its answer are written in one transaction. A repeat gets
  the first answer; a refusal is kept too, so a late first copy does nothing after it. A number
  belongs to its person. Only the database is covered: an act that sends a letter or starts a
  process outside the transaction may not be `once`. An `after_transaction` hook is refused.

      defmodule MyApp.Repo.Migrations.OnceMarks do
        use Ecto.Migration
        def up, do: AshLiveVue.Once.create_table()
        def down, do: AshLiveVue.Once.drop_table()
      end
  """
  defmodule Late do
    @moduledoc "The connection was gone for longer than the act may wait."
    defexception message: "not sent: the connection was gone for too long"
  end

  @kept "2 days"

  def create_table do
    Ecto.Migration.execute("""
    CREATE TABLE ash_once_marks (
      owner text NOT NULL,
      id uuid NOT NULL,
      reply jsonb,
      at timestamptz NOT NULL DEFAULT now(),
      PRIMARY KEY (owner, id)
    )
    """)

    Ecto.Migration.execute("CREATE INDEX ash_once_marks_at ON ash_once_marks (at)")
  end

  def drop_table, do: Ecto.Migration.execute("DROP TABLE ash_once_marks")

  @doc false
  def run(resource, owner, once, work, refusal) do
    case once do
      %{"id" => id, "left" => left, "who" => ^owner} when is_binary(owner) and is_number(left) ->
        work = if left > 0, do: work, else: fn -> {:error, %Late{}} end

        case Ecto.UUID.dump(id) do
          {:ok, id} -> mark(resource, [owner, id], work, refusal)
          :error -> refusal.(%Late{})
        end

      _ ->
        refusal.(%Late{})
    end
  end

  defp mark(resource, key, work, refusal) do
    if :rand.uniform(200) == 1,
      do: sql("DELETE FROM ash_once_marks WHERE at < now() - interval '#{@kept}'", [])

    case Ash.transact(resource, fn -> first(key, work) end) do
      {:ok, reply} ->
        reply

      # the changes are rolled back; the refusal takes the number, so no late copy can.
      # Ash wraps the error on its way out of the transaction, the words need the first one
      {:error, wrapped} ->
        reply = refusal.(Process.delete(__MODULE__) || wrapped)
        if refuse(key, reply), do: reply, else: kept(key)
    end
  end

  # a second copy at the same moment waits here until the first one commits
  defp first(key, work) do
    if new?(key) do
      case work.() do
        {:ok, data} ->
          reply = %{ok: true, data: data}
          keep(key, reply)
          reply

        {:error, error} ->
          Process.put(__MODULE__, error)
          {:error, error}
      end
    else
      kept(key)
    end
  end

  defp new?(key),
    do:
      sql("INSERT INTO ash_once_marks (owner, id) VALUES ($1, $2) ON CONFLICT DO NOTHING", key).num_rows ==
        1

  # in one statement: a mark without its answer is never seen. False: another copy, started after
  # the rollback, has its answer there already
  defp refuse(key, reply),
    do:
      sql(
        "INSERT INTO ash_once_marks (owner, id, reply) VALUES ($1, $2, $3) ON CONFLICT DO NOTHING",
        key ++ [reply]
      ).num_rows == 1

  defp keep(key, reply),
    do: sql("UPDATE ash_once_marks SET reply = $3 WHERE owner = $1 AND id = $2", key ++ [reply])

  defp kept(key) do
    %{rows: [[reply]]} = sql("SELECT reply FROM ash_once_marks WHERE owner = $1 AND id = $2", key)

    case reply do
      %{"ok" => true, "data" => data} -> %{ok: true, data: data}
      %{"code" => code, "error" => error} -> field(%{ok: false, code: code, error: error}, reply)
    end
  end

  defp field(refusal, %{"field" => field}), do: Map.put(refusal, :field, field)
  defp field(refusal, _reply), do: refusal

  defp sql(text, params), do: AshLiveVue.config(:repo).query!(text, params)
end
