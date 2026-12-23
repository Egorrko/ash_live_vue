defmodule AshLiveVue.Conflict do
  @moduledoc """
  An update that the page sent with what the fields were (`useEdit`), and somebody else has changed
  one of them since. Nothing is written; the page is told the code `conflict` and the `field`, never
  the value: that it reads from its data, with the rights of its person.

  `config :ash_live_vue, error:` gets it as any other error, to say it in the language of the person.
  """
  use Splode.Error, fields: [:field], class: :invalid

  @impl true
  def message(_error), do: "Someone else has changed it meanwhile."
end
