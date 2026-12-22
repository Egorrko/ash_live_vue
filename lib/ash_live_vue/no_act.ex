defmodule AshLiveVue.NoAct do
  @moduledoc """
  The page calls what the server does not know: it was opened before a deploy.

  The `:error` function of the config may give it words in the person's language.
  """
  use Splode.Error, fields: [], class: :invalid

  @impl true
  def message(_error), do: "This page is out of date. Reload it."
end
