defmodule BothSides do
  @moduledoc """
  Write a rule once in Elixir and call the same rule from TypeScript.

      defmodule Shop.Transfer do
        use BothSides

        @type limits :: %{balance: integer(), fee_pct: non_neg_integer()}

        @doc "The fee, rounded up"
        @browser true
        @spec fee(integer(), non_neg_integer()) :: integer()
        def fee(amount, pct), do: div(amount * pct + 99, 100)

        @browser true
        @spec stop(integer(), limits()) :: :empty | :insufficient | nil
        def stop(amount, limits) do
          cond do
            amount < 1 -> :empty
            amount > limits.balance -> :insufficient
            true -> nil
          end
        end
      end

  `mix compile` writes `transfer.js` and `transfer.d.ts`:

      import { fee, stop } from "@/both_sides/shop/transfer"
      stop(100, { balance: 50, fee_pct: 5 }) // "insufficient"

  The types come from `@spec` and `@type`. A function the compiler cannot carry over exactly
  is a compile error that names the call in the way, never an approximation.

  The browser's answer is a hint for the person; the server runs the same function on its own
  data and decides.
  """

  defmacro __using__(_opts) do
    quote do
      Module.register_attribute(__MODULE__, :browser, [])
      Module.register_attribute(__MODULE__, :both_sides, accumulate: true)
      @on_definition BothSides
      @before_compile BothSides
    end
  end

  @doc false
  def __on_definition__(env, kind, name, args, _guards, _body) do
    if Module.get_attribute(env.module, :browser) do
      Module.delete_attribute(env.module, :browser)

      if kind != :def do
        raise CompileError,
          file: env.file,
          line: env.line,
          description:
            "@browser true is for a public function, #{name}/#{length(args)} is #{kind}"
      end

      Module.put_attribute(env.module, :both_sides, {name, length(args), env.line})
    end
  end

  @doc false
  defmacro __before_compile__(env) do
    functions = env.module |> Module.get_attribute(:both_sides) |> Enum.reverse()

    quote do
      @doc false
      def __both_sides__, do: unquote(Macro.escape(functions))
    end
  end
end
