defmodule Shop.Bad do
  use BothSides

  @browser true
  @spec now() :: integer()
  def now, do: 1

  @browser true
  @spec load(integer()) :: integer()
  def load(id), do: id |> fetch() |> length()
  defp fetch(id), do: :ets.lookup(:shop, id)

  @browser true
  def untyped(x), do: x

  @browser true
  @spec who(pid()) :: boolean()
  def who(p), do: is_pid(p)

  @browser true
  @spec twice?(String.t()) :: boolean()
  def twice?(s), do: s =~ ~r/(a)\1/
end
