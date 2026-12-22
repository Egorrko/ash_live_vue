defmodule AshLiveVue.Refusal do
  @moduledoc """
  A refusal with a code the page can tell from others, out of a generic action:

      {:error, AshLiveVue.Refusal.new(:too_many_runs, "You already have 5 queries running")}

  Ash turns any other exception of a generic action into its text, and the code is lost.
  """
  use Splode.Error, fields: [:code, :text], class: :invalid

  def new(code, text), do: exception(code: code, text: text)

  @impl true
  def message(%{text: text}), do: text
end
