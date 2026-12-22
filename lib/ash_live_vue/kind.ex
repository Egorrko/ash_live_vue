defmodule AshLiveVue.Kind do
  @moduledoc """
  A kind of declaration beside `data`, `act` and `state`. `run` is one (`AshLiveVue.Run`); an
  application adds its own without a change here:

      defmacro tile(name, start, opts \\\\ []) do
        quote do: part(MyApp.Tile, unquote(name), [start: unquote(start)] ++ unquote(opts))
      end

  What a part shows is the assign of its name; what it remembers for itself (`kept/2`, `keep/3`)
  is not an assign, so the page is never sent it. `:on` works as for `data`: `read/4` is called.
  """
  alias Phoenix.LiveView.Socket

  @doc "The screen mounts: the assign gets its first value."
  @callback init(name :: atom(), opts :: keyword(), Socket.t()) :: Socket.t()

  @doc "What it depends on changed (`:all`), or the screen asked for some `keys` (`AshLiveVue.rerun/3`)."
  @callback read(name :: atom(), opts :: keyword(), keys :: :all | [term()], Socket.t()) ::
              Socket.t()

  @doc "A message to the screen; `:other` when it is not for this part."
  @callback info(name :: atom(), opts :: keyword(), message :: term(), Socket.t()) ::
              {:ok, Socket.t()} | :other

  @doc "What the part `name` remembers; nil at first."
  def kept(socket, name), do: socket.private.ash_live_vue.kept[name]

  def keep(socket, name, value) do
    private = socket.private.ash_live_vue
    private = %{private | kept: Map.put(private.kept, name, value)}
    Phoenix.LiveView.put_private(socket, :ash_live_vue, private)
  end
end
