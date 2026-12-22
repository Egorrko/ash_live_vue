defmodule Shop.Groups do
  use BothSides

  @browser true
  @spec swap(String.t()) :: String.t()
  def swap(text), do: String.replace(text, ~r/(\w)-(\d)?/u, "\\2:\\1\\0\\g{1}\\\\\\x")

  @browser true
  @spec bytes(String.t()) :: String.t()
  def bytes(text), do: Regex.replace(~r/([0-9-]+)/, text, "<\\1>")

  @browser true
  @spec bar(0..9) :: String.t()
  def bar(n), do: String.duplicate("▪", n) <> String.pad_leading("", n, "-")
end

defmodule Shop.Refuses do
  use BothSides

  @browser true
  @spec twice(String.t()) :: String.t()
  def twice(text), do: String.replace(text, "", "-")
end
