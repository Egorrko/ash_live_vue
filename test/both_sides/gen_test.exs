defmodule BothSides.GenTest do
  use ExUnit.Case, async: true

  @moduletag :tmp_dir

  test "types come from the @spec, constants keep their values", %{tmp_dir: dir} do
    assert BothSides.Gen.write([Shop.Transfer], dir, :shop) == []
    dts = File.read!(Path.join(dir, "transfer.d.ts"))

    assert dts =~
             "export type Limits = { balance: number | null; fee_pct: number; left: number | null }"

    assert dts =~ ~s(export type Stop = "empty" | "too_small" | "insufficient" | "day_cap")

    assert dts =~
             "/** The fee, rounded up */\nexport function fee(amount: number, pct: number): number"

    assert dts =~
             "quote(amount: number, limits: Limits): { fee: number; got: number; stop: Stop | null }"

    assert dts =~
             ~s(export const limits: { readonly "comment_max": 60; readonly "kinds": readonly ["gift", "debt"] })
  end

  test "what the browser cannot run is an error with the reason", %{tmp_dir: dir} do
    problems = BothSides.Gen.write([Shop.Bad], dir, :shop)
    text = Enum.map_join(problems, "\n", fn {Shop.Bad, m} -> AshLiveVue.Mistake.show(m) end)
    # the call in the way is underlined where it stands
    assert text =~
             ~r/ --> test\/support\/bad.ex:11:23\n.*\n.*:ets.lookup\(:shop, id\)\n.*\^{11}\n/

    assert text =~ "help: pass its result as an argument"

    assert text =~
             "load/1 cannot run in the browser: calls :ets.lookup/2 (through Shop.Bad.fetch/1)" or
             text =~ "load/1 cannot run in the browser: calls :ets.lookup/2"

    assert text =~ "untyped/1 has no @spec"
    assert text =~ "who/1 uses the type pid(), which has no TypeScript counterpart"
    assert text =~ "twice?/1 cannot run in the browser: the regex ~r/(a)\\1/ has"
    refute File.exists?(Path.join(dir, "bad.js"))
  end

  test "what two modules call is written once", %{tmp_dir: dir} do
    assert BothSides.Gen.write([Shop.Left, Shop.Right], dir, :shop) == []
    read = &File.read!(Path.join(dir, &1))

    assert read.("shared.js") =~ "function Enum_sort"
    # a rule of another module comes along
    assert read.("shared.js") =~ ~r/function \w*Left_fee/
    refute read.("left.js") =~ "function Enum_"
    refute read.("right.js") =~ "function Enum_"
    File.write!(Path.join(dir, "package.json"), ~s({"type":"module"}))

    js = """
    import { top } from "./left.js"
    import { low } from "./right.js"
    console.log(JSON.stringify([top([1, 30, 20], 2), low([10, 30, 20], 2)]))
    """

    File.write!(Path.join(dir, "run.js"), js)
    assert {"[[30,20],[1,2]]\n", 0} = System.cmd("node", [Path.join(dir, "run.js")])
  end

  test "a file of a module that is gone is removed, others stay", %{tmp_dir: dir} do
    File.write!(Path.join(dir, "mine.ts"), "export {}")
    BothSides.Gen.write([Shop.Transfer, Shop.Text], dir, :shop)
    BothSides.Gen.write([Shop.Transfer], dir, :shop)

    assert dir |> File.ls!() |> Enum.sort() ==
             ~w(codec.js mine.ts runtime.js shared.js transfer.d.ts transfer.js)
  end
end
