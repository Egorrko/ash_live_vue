defmodule Shop.Left do
  use BothSides

  @browser true
  @spec top([integer()], non_neg_integer()) :: [integer()]
  def top(xs, n), do: xs |> Enum.sort(:desc) |> Enum.take(n)

  @spec fee(integer()) :: integer()
  def fee(x), do: div(x, 10)
end

defmodule Shop.Right do
  use BothSides

  @browser true
  @spec low([integer()], non_neg_integer()) :: [integer()]
  def low(xs, n), do: xs |> Enum.sort() |> Enum.take(n) |> Enum.map(&Shop.Left.fee/1)
end
