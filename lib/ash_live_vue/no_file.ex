defmodule AshLiveVue.NoFile do
  @moduledoc """
  An act of a file (`files:`) was called with none picked, or while it is still on its way
  (`sending?`). The `error` of the config gives the words.
  """
  use Splode.Error, fields: [sending?: false], class: :invalid

  @impl true
  def message(%{sending?: true}), do: "The file is still being sent"
  def message(_), do: "Pick a file first"
end
