defmodule AshLiveVue.Value do
  @moduledoc false
  # What Ash lets through and no database keeps: a text with a null byte, an integer of more than
  # 64 bits. Asked of all that a page sends, before it goes anywhere: later it is an error of the
  # database, which names no field and kills a screen that reads by it.

  @most 2 ** 63

  @doc "What is wrong with a value as the page sent it, in words; nil: nothing."
  def wrong(%{} = map), do: Enum.find_value(map, fn {key, value} -> text(key) || wrong(value) end)
  def wrong(list) when is_list(list), do: Enum.find_value(list, &wrong/1)
  def wrong(value), do: text(value) || number(value)

  @doc """
  The same of an input of an action. The number is the one that its type makes of it: "5" may be an
  integer, and a big one may be a decimal; in a map it goes into a JSON, which has no limit.
  """
  def wrong(value, type, constraints) do
    with nil <- text(value),
         {:ok, cast} <- Ash.Type.cast_input(type, value, constraints) do
      number(cast)
    else
      text when is_binary(text) -> text
      # Ash has its own words for that
      _ -> nil
    end
  end

  @doc "The error, as Ash would give it: the application may have other words for it."
  def error(field, text),
    do: Ash.Error.Changes.InvalidArgument.exception(field: field, message: text)

  defp text(%{} = map), do: Enum.find_value(map, fn {key, value} -> text(key) || text(value) end)
  defp text(list) when is_list(list), do: Enum.find_value(list, &text/1)

  defp text(value) when is_binary(value),
    do: if(String.contains?(value, "\0"), do: "has a character that cannot be saved")

  defp text(_value), do: nil

  defp number(list) when is_list(list), do: Enum.find_value(list, &number/1)
  defp number(n) when is_integer(n) and (n >= @most or n < -@most), do: "is out of range"
  defp number(_value), do: nil
end
