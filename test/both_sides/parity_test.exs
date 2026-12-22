defmodule BothSides.ParityTest do
  use ExUnit.Case, async: true

  test "groups in a replacement" do
    BothSides.Parity.check!(Shop.Groups, runs: 5000, samples: ["a-1", "ж-", "x-y-2"])
  end

  test "an answer the browser declines fails the check" do
    assert_raise RuntimeError, ~r/browser: refused/, fn ->
      BothSides.Parity.check!(Shop.Refuses)
    end

    assert %{twice: %{refused: 1000}} = BothSides.Parity.check!(Shop.Refuses, refusals: true)
  end

  test "numbers and limits", do: IO.inspect(BothSides.Parity.check!(Shop.Transfer, runs: 5000))

  test "texts and regexes",
    do:
      IO.inspect(
        BothSides.Parity.check!(Shop.Text,
          runs: 5000,
          samples: ["a@b.io", "word-12z", "Иван Петров", "a@b.io\n"]
        )
      )

  test "dates, floats, records",
    do:
      IO.inspect(
        BothSides.Parity.check!(Shop.Period,
          runs: 5000,
          samples: ["2026-02-29", "2024-02-29", "+2026-01-02"]
        )
      )
end
