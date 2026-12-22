defmodule BothSides.AshTest do
  use ExUnit.Case, async: true

  @moduletag :tmp_dir

  # the browser may leave a check to the server, it may never refuse what the server accepts
  test "check() refuses the fields Ash refuses", %{tmp_dir: dir} do
    assert BothSides.Gen.write([Shop.Forms], dir, :shop) == []
    :rand.seed(:exsss, {1, 2, 3})

    values = %{
      name: ["a", "abcdefgh", "abcdefghi", "Abc", "", " ", nil, " abc ", "ñ", "a🙂🙂🙂🙂🙂🙂🙂", "a👨‍👩‍👧👨‍👩‍👧"],
      note: ["1", "12345", "123456", "x", "", nil, "1\n"],
      port: [1, 0, 65_535, 65_536, "80", "x", nil, ""],
      engine: ["postgres", "mysql", "oracle", "", nil],
      tags: [[], ["a"], ["a", "b", "c"], nil, [""]],
      secret: ["abc", "ab", "  ab  ", nil, ""]
    }

    inputs =
      for _ <- 1..2000 do
        for {k, vs} <- values, :rand.uniform(8) > 1, into: %{}, do: {k, Enum.random(vs)}
      end

    File.write!(Path.join(dir, "in.json"), JSON.encode!(inputs))
    File.write!(Path.join(dir, "package.json"), ~s({"type":"module"}))

    File.write!(Path.join(dir, "run.js"), """
    import { readFileSync } from "node:fs"
    import { check } from "./form.js"
    import { connection } from "./forms.js"
    const inputs = JSON.parse(readFileSync(new URL("in.json", import.meta.url)))
    console.log(JSON.stringify(inputs.map(i => Object.keys(check(connection, i)).sort())))
    """)

    {out, 0} = System.cmd("node", [Path.join(dir, "run.js")])

    for {input, browser} <- Enum.zip(inputs, JSON.decode!(out)) do
      changeset = Ash.Changeset.for_create(Shop.Connection, :create, input)
      server = changeset.errors |> Enum.flat_map(&fields/1) |> Enum.uniq() |> Enum.sort()

      # tags are required for mysql only: a check with a condition is the server's
      server =
        if input[:engine] == "mysql" and "tags" not in browser,
          do: server -- ["tags"],
          else: server

      assert {input, browser} == {input, server}
    end
  end

  defp fields(%{field: f}) when not is_nil(f), do: [to_string(f)]
  defp fields(%{fields: fs}), do: Enum.map(fs, &to_string/1)
end
