defmodule AshLiveVue.AtOnce.Copy do
  @moduledoc false
  # A second database with the tables of the first and with the rows that this test sees. What is
  # done in it is really committed, by connections of its own, and the first database hears nothing:
  # neither the tests beside this one nor a run that was killed leave a trace there.

  alias Ecto.Adapters.SQL

  # `SQL.query!` with `pid` asks the copy, with `repo` the sandbox, whatever `on/2` has set
  defstruct [:repo, :pid, :from, :tables, :empty]

  @suffix "_at_once"
  @ours "n.nspname NOT LIKE 'pg\\_%' AND n.nspname <> 'information_schema'"
  @event [:ash_live_vue, :at_once]

  @doc "The event of telemetry after each query in a copy."
  def event, do: @event ++ [:query]

  @doc """
  Calls `fun` with a copy of what the sandbox of this process has. One at a time: the lock is held
  until the transaction, or the savepoint around this, ends.
  """
  def with(repo, connections, migrations, fun) do
    SQL.query!(repo, "SELECT pg_advisory_xact_lock(hashtext('ash_live_vue_at_once'))", [],
      timeout: :infinity
    )

    copy = start!(repo, connections, migrations)

    try do
      copy = read(copy)
      SQL.query!(copy.pid, "TRUNCATE #{Enum.map_join(copy.tables, ", ", &elem(&1, 0))}", [])
      result = fun.(copy)
      on(copy, fn -> {:ok, _} = repo.transaction(fn -> empty(copy) end) end)
      result
    after
      Supervisor.stop(copy.pid)
    end
  end

  @doc "Calls `fun` in this process with the repo leading to the copy."
  def on(%{repo: repo, pid: pid}, fun) do
    before = repo.put_dynamic_repo(pid)

    try do
      fun.()
    after
      repo.put_dynamic_repo(before)
    end
  end

  @doc "Puts the rows there as the test has them, whatever was done to them."
  def reset(copy) do
    on(copy, fn ->
      {:ok, _} =
        copy.repo.transaction(fn ->
          empty(copy)

          for {table, columns, [_ | _] = rows} <- copy.tables do
            names = Enum.join(columns, ", ")
            values = Enum.map_join(columns, ", ", &"(r.x).#{&1}")

            SQL.query!(
              copy.pid,
              "INSERT INTO #{table} (#{names}) OVERRIDING SYSTEM VALUE SELECT #{values} " <>
                "FROM (SELECT v::#{table} AS x FROM unnest($1::text[]) AS v OFFSET 0) AS r",
              [rows]
            )
          end
        end)
    end)
  end

  @doc """
  All that is in it now, `%{table => %{key => row}}`: the row as JSON has it, without what the database
  makes of the other columns.
  """
  def rows(%{pid: pid, tables: tables}) do
    tables = Enum.with_index(tables)

    sql =
      Enum.map_join(tables, " UNION ALL ", fn {{table, _, _}, i} ->
        "SELECT #{i}, to_jsonb(alv_row)::text FROM ONLY #{table} AS alv_row"
      end)

    found = if tables == [], do: [], else: SQL.query!(pid, sql, []).rows
    found = Enum.group_by(found, &hd/1, &List.last/1)
    keys = keys(pid)

    for {{table, columns, _}, i} <- tables, into: %{} do
      rows =
        for {text, n} <- Enum.with_index(found[i] || []), into: %{} do
          row = text |> Jason.decode!() |> Map.take(Enum.map(columns, &unquoted/1))
          # one without a primary key is known by its place alone
          {if(key = keys[table], do: Map.take(row, key), else: n), row}
        end

      {String.replace_prefix(table, "public.", ""), rows}
    end
  end

  # `read/1` names the columns as SQL wants them
  defp unquoted(~s(") <> name),
    do: name |> String.slice(0..-2//1) |> String.replace(~s(""), ~s("))

  defp unquoted(name), do: name

  defp keys(pid) do
    %{rows: rows} =
      SQL.query!(
        pid,
        """
        SELECT format('%I.%I', n.nspname, c.relname), array_agg(a.attname::text)
          FROM pg_index i JOIN pg_class c ON c.oid = i.indrelid
          JOIN pg_namespace n ON n.oid = c.relnamespace
          JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum = ANY(i.indkey)
          WHERE i.indisprimary AND #{@ours}
          GROUP BY 1
        """,
        []
      )

    Map.new(rows, fn [table, columns] -> {table, columns} end)
  end

  # in a transaction. The rows are right as they are: no trigger, no order of the foreign keys, neither
  # here nor for what the transaction puts in after it
  defp empty(copy) do
    SQL.query!(copy.pid, "SET LOCAL session_replication_role = replica", [])
    SQL.query!(copy.pid, copy.empty, [])
  end

  ## the database

  defp start!(repo, connections, migrations) do
    %{rows: [[from]]} = SQL.query!(repo, "SELECT current_database()", [])
    config = config(repo, name(from), connections)
    made = create!(repo, config)
    copy = %__MODULE__{repo: repo, from: from, pid: connect!(repo, config)}

    cond do
      same?(copy) ->
        copy

      # the tables have changed since the last time: a new migration, or an old one written anew
      made == :already_up and migrated?(copy, migrations) ->
        copy

      true ->
        Supervisor.stop(copy.pid)
        :ok = repo.__adapter__().storage_down([force_drop: true] ++ config)
        create!(repo, config)
        copy = %{copy | pid: connect!(repo, config)}
        migrate(copy, migrations)
        if not same?(copy), do: differs!(copy, config)
        copy
    end
  end

  defp name(from) do
    # of 63 bytes at most
    if byte_size(from <> @suffix) <= 63,
      do: from <> @suffix,
      else: String.slice(from, 0, 30) <> "_#{:erlang.phash2(from)}" <> @suffix
  end

  defp config(repo, database, connections) do
    config = repo.config()

    Keyword.merge(config,
      name: nil,
      url: nil,
      database: database,
      pool: DBConnection.ConnectionPool,
      pool_size: connections,
      telemetry_prefix: @event,
      log: false,
      # nothing here has to outlive a crash of the server
      parameters: Keyword.merge(config[:parameters] || [], synchronous_commit: "off")
    )
  end

  defp create!(repo, config) do
    case repo.__adapter__().storage_up(config) do
      :ok ->
        :ok

      {:error, :already_up} ->
        :already_up

      {:error, why} ->
        raise "AshLiveVue.AtOnce needs a database of its own beside that of the tests, and " <>
                "#{config[:database]} was not made: #{inspect(why)}"
    end
  end

  defp connect!(repo, config) do
    {:ok, pid} = repo.start_link(config)
    %{rows: [[database]]} = SQL.query!(pid, "SELECT current_database()", [])

    # what is there will be deleted: never in another one
    if database != config[:database] do
      Supervisor.stop(pid)

      raise "#{inspect(repo)} connects to #{database} whatever it is told: its init/2 may not " <>
              "overwrite the :database that start_link/1 is given (AshLiveVue.AtOnce)"
    end

    pid
  end

  defp migrated?(copy, migrations) do
    migrate(copy, migrations)
    same?(copy)
  rescue
    _ -> false
  end

  defp migrate(%{repo: repo, pid: pid} = copy, migrations) do
    source = migrations || Ecto.Migrator.migrations_path(repo)

    on(copy, fn ->
      Ecto.Migrator.run(repo, source, :up, all: true, log: false, dynamic_repo: pid)
    end)
  end

  ## what it has

  defp same?(copy), do: shape(copy.repo) == shape(copy.pid)

  defp differs!(copy, config) do
    [test, own] = [shape(copy.repo), shape(copy.pid)]
    Supervisor.stop(copy.pid)
    lines = &Enum.map_join(Enum.take(&1, 10), "\n", fn line -> "  " <> line end)

    raise """
    the migrations do not make the database that the tests have, so what happens at once in \
    #{config[:database]} would prove nothing.

    Only in #{copy.from}:
    #{lines.(test -- own)}

    Only after the migrations:
    #{lines.(own -- test)}

    Migrate the database of the tests, or say where its migrations are: `migrations:`, as \
    `Ecto.Migrator.run/4` takes them.
    """
  end

  @of_extension "SELECT 1 FROM pg_depend e WHERE e.deptype = 'e' AND e.objid ="

  # all that decides whether a row is taken
  defp shape(repo) do
    sql = """
    SELECT format('column %s.%s.%s %s %s, %s%s%s %s', n.nspname, c.relname, a.attname,
        row_number() OVER (PARTITION BY c.oid ORDER BY a.attnum),
        format_type(a.atttypid, a.atttypmod), a.attnotnull, a.attidentity, a.attgenerated,
        pg_get_expr(d.adbin, d.adrelid))
      FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
      LEFT JOIN pg_attrdef d ON d.adrelid = c.oid AND d.adnum = a.attnum
      WHERE c.relkind IN ('r', 'p') AND a.attnum > 0 AND NOT a.attisdropped AND #{@ours}
    UNION ALL
    SELECT pg_get_indexdef(i.indexrelid) || CASE WHEN i.indisvalid THEN '' ELSE ' invalid' END
      FROM pg_index i JOIN pg_class c ON c.oid = i.indrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace WHERE #{@ours}
    UNION ALL
    SELECT format('constraint %s on %s.%s %s', k.conname, n.nspname, c.relname,
        pg_get_constraintdef(k.oid))
      FROM pg_constraint k JOIN pg_class c ON c.oid = k.conrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace WHERE k.contype <> 'n' AND #{@ours}
    UNION ALL
    SELECT pg_get_triggerdef(t.oid) || ' ' || t.tgenabled::text
      FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace WHERE NOT t.tgisinternal AND #{@ours}
    UNION ALL
    SELECT format('function %s.%s(%s) %s', n.nspname, p.proname,
        pg_get_function_identity_arguments(p.oid), md5(p.prosrc))
      FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE #{@ours} AND NOT EXISTS (#{@of_extension} p.oid)
    """

    %{rows: rows} = SQL.query!(repo, sql, [])
    rows |> List.flatten() |> Enum.sort()
  end

  # {table, columns, rows} of all that the test sees; what is generated is generated again
  defp read(%{repo: repo, pid: pid} = copy) do
    migrations = repo.config()[:migration_source] || "schema_migrations"

    %{rows: tables} =
      SQL.query!(
        repo,
        """
        SELECT format('%I.%I', n.nspname, c.relname),
            array_agg(format('%I', a.attname) ORDER BY a.attnum)
              FILTER (WHERE a.attgenerated::text = '')
          FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
          JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped
          WHERE c.relkind = 'r' AND c.relname <> $1 AND #{@ours}
            AND NOT EXISTS (#{@of_extension} c.oid)
          GROUP BY 1 ORDER BY 1
        """,
        [migrations]
      )

    tables =
      for [table, columns] <- tables do
        %{rows: rows} =
          SQL.query!(repo, "SELECT alv_row::text FROM ONLY #{table} AS alv_row", [],
            timeout: 60_000
          )

        {table, columns || [], if(columns, do: List.flatten(rows), else: [])}
      end

    # the next number of a sequence is not one that a row has already
    %{rows: sequences} =
      SQL.query!(
        repo,
        "SELECT format('%I.%I', schemaname, sequencename), last_value FROM pg_sequences " <>
          "WHERE last_value IS NOT NULL",
        []
      )

    for [name, last] <- sequences,
        do: SQL.query!(pid, "SELECT setval($1::text::regclass, $2)", [name, last])

    empty = Enum.map_join(tables, " ", fn {table, _, _} -> "DELETE FROM ONLY #{table};" end)

    %{copy | tables: tables, empty: "DO $alv$ BEGIN #{empty} END $alv$"}
  end
end
