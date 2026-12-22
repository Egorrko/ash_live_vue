defmodule Shop.Transfer do
  use BothSides

  @type limits :: %{
          balance: integer() | nil,
          fee_pct: 0..90,
          left: integer() | nil
        }
  @type stop :: :empty | :too_small | :insufficient | :day_cap

  @doc "The fee, rounded up"
  @browser true
  @spec fee(integer(), non_neg_integer()) :: integer()
  def fee(amount, pct), do: div(amount * pct + 99, 100)

  @browser true
  @spec quote(integer(), limits()) :: %{fee: integer(), got: integer(), stop: stop() | nil}
  def quote(amount, limits) do
    fee = fee(amount, limits.fee_pct)

    stop =
      cond do
        amount < 1 -> :empty
        amount - fee < 1 -> :too_small
        limits.balance && amount > limits.balance -> :insufficient
        limits.left && amount > limits.left -> :day_cap
        true -> nil
      end

    %{fee: fee, got: amount - fee, stop: stop}
  end

  @doc "What the form may ask for"
  @browser true
  def limits, do: %{comment_max: 60, kinds: [:gift, :debt]}
end

defmodule Shop.Text do
  use BothSides

  @browser true
  @spec email?(String.t()) :: boolean()
  def email?(s), do: Regex.match?(~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/, s)

  @browser true
  @spec email_u?(String.t()) :: boolean()
  def email_u?(s), do: s =~ ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/u

  @browser true
  @spec slug(String.t()) :: String.t()
  def slug(s), do: s |> String.trim() |> String.replace(~r/[^a-z0-9]+/i, "-")

  @browser true
  @spec clean(String.t()) :: String.t()
  def clean(s), do: String.replace(s, ~r/\s+/u, " ") |> String.slice(0, 20)

  @browser true
  @spec words(String.t()) :: [String.t()]
  def words(s), do: String.split(s, ~r/\W+/u)

  @browser true
  @spec parts(String.t()) :: [String.t()] | nil
  def parts(s), do: Regex.run(~r/^(\w+)(?:-(\d+))?(z)?$/u, s)

  @browser true
  @spec name(String.t()) :: {:ok, String.t()} | {:error, :blank | :long | :bad}
  def name(s) do
    s = String.trim(s)

    cond do
      s == "" -> {:error, :blank}
      String.length(s) > 12 -> {:error, :long}
      not String.match?(s, ~r/\A[\p{L}\d][\p{L}\d _.-]*\z/u) -> {:error, :bad}
      true -> {:ok, s}
    end
  end
end

defmodule Shop.Period do
  use BothSides

  @type range :: %{from: Date.t() | nil, to: Date.t() | nil}

  @browser true
  @spec parse(String.t()) :: {:ok, Date.t()} | {:error, atom()}
  def parse(s), do: Date.from_iso8601(s)

  @browser true
  @spec days(range()) :: integer() | nil
  def days(%{from: %Date{} = a, to: %Date{} = b}),
    do: if(Date.compare(a, b) == :gt, do: nil, else: Date.diff(b, a) + 1)

  def days(_), do: nil

  @browser true
  @spec shift(Date.t(), integer()) :: %{
          day: Date.t(),
          dow: 1..7,
          last: Date.t(),
          first: Date.t(),
          long: integer(),
          text: String.t()
        }
  def shift(d, n) do
    d = Date.add(d, n * 37)

    %{
      day: d,
      dow: Date.day_of_week(d),
      last: Date.end_of_month(d),
      first: Date.beginning_of_month(d),
      long: Date.days_in_month(d),
      text: "#{d}"
    }
  end

  @browser true
  @spec total([%{price: float(), n: pos_integer()}], %{optional(String.t()) => integer()}) ::
          {number(), integer()}
  def total(rows, extra) do
    {rows |> Enum.map(&(&1.price * &1.n)) |> Enum.sum(), extra |> Map.values() |> Enum.sum()}
  end
end
