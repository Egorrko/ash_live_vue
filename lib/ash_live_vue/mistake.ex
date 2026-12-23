defmodule AshLiveVue.Mistake do
  @moduledoc """
  A mistake in what a screen declares, told so that the next edit is clear: what is wrong, the place
  in the source, what would be right.

      act :grant hides :tabel_id, the action takes no such input
        --> lib/demo/teams_live.ex:12:49
         |
      12 |   act :grant, Team, :grant_viewer, hide: [:tabel_id], add: &open/1
         |                                           ^^^^^^^^^
         = Demo.Team.grant_viewer takes :table_id, :user_id
         = help: did you mean :table_id?
  """

  require Logger

  defstruct [:at, :title, words: [], notes: [], help: []]

  @type t :: %__MODULE__{
          at: {file :: String.t(), line :: pos_integer()} | nil,
          title: String.t(),
          words: [String.t()],
          notes: [String.t()],
          help: [String.t()]
        }

  # a declaration longer than this is not searched to its end
  @most 60

  @doc """
  `:word` is what to underline: a text, or an atom, found as `:name` or `name:` from the line of
  the declaration on; `:note` and `:help` are a text, a list or nil.
  """
  @spec new(t()[:at], String.t(), keyword()) :: t()
  def new(at, title, opts \\ []) do
    %__MODULE__{
      at: at,
      title: title,
      words: words(opts[:word]),
      notes: texts(opts[:note]),
      help: texts(opts[:help])
    }
  end

  defp texts(list), do: list |> List.wrap() |> Enum.reject(&(&1 in [nil, ""]))

  defp words(nil), do: []
  defp words(word) when is_binary(word), do: [word]

  defp words(word) when is_atom(word) do
    case inspect(word) do
      ":" <> name = text -> [text, name <> ":"]
      module -> [module, module |> String.split(".") |> List.last()]
    end
  end

  @doc "The name that was probably meant, as a line of help; nil when none is close."
  @spec near(term(), [term()]) :: String.t() | nil
  def near(name, _names) when not is_atom(name) and not is_binary(name), do: nil

  def near(name, names) do
    name = name |> to_string() |> String.slice(0, 80)

    best =
      names
      |> Enum.map(&{String.jaro_distance(to_string(&1), name), &1})
      |> Enum.max(fn -> {0, nil} end)

    case best do
      {close, found} when close > 0.8 -> "did you mean #{inspect(found)}?"
      _ -> nil
    end
  end

  @doc "The names as one line."
  @spec list([term()]) :: String.t()
  def list([]), do: "nothing"
  def list(names), do: Enum.map_join(names, ", ", &inspect/1)

  @doc "A name that a page has sent, short: it may send anything."
  @spec given(term()) :: String.t()
  def given(name) when is_binary(name), do: inspect(name, printable_limit: 80)
  def given(other), do: kind(other)

  @doc "What a value is, not what is in it: a person may have written it."
  @spec kind(term()) :: String.t()
  def kind(nil), do: "nil"
  def kind(value) when is_boolean(value), do: "a boolean"
  def kind(value) when is_number(value), do: "a number"
  def kind(value) when is_binary(value), do: "a text"
  def kind(value) when is_list(value), do: "a list"

  def kind(value) when is_map(value) do
    case value |> Map.keys() |> Enum.take(5) do
      [] -> "an empty map"
      keys -> "a map with #{Enum.map_join(keys, ", ", &given/1)}"
    end
  end

  def kind(_value), do: "another kind of value"

  @doc "Says it in the log: a call of a page that the screen cannot take."
  @spec warn(t()) :: :ok
  def warn(%__MODULE__{} = mistake), do: Logger.warning(fn -> show(mistake) end)

  @doc "The place as an editor opens it, `lib/demo/teams_live.ex:12`."
  @spec place({String.t(), pos_integer()} | nil) :: String.t()
  def place(nil), do: "an unknown place"
  def place({file, line}), do: "#{file}:#{line}"

  @doc "The line and the column of what is wrong."
  @spec position(t()) :: {pos_integer(), pos_integer()} | pos_integer()
  def position(%__MODULE__{at: nil}), do: 0

  def position(%__MODULE__{at: {_file, line}} = mistake) do
    case find(mistake) do
      {_first, line, column, _word} -> {line, column}
      nil -> line
    end
  end

  @doc "The whole text."
  @spec show(t()) :: String.t()
  def show(%__MODULE__{} = mistake) do
    {lines, width} = source(mistake)
    pad = String.duplicate(" ", width)
    notes = Enum.map(mistake.notes, &"#{pad} = #{indent(&1, width)}")
    help = Enum.map(mistake.help, &"#{pad} = help: #{indent(&1, width)}")
    Enum.join([mistake.title | lines] ++ notes ++ help, "\n")
  end

  defp indent(text, width),
    do: String.replace(text, "\n", "\n" <> String.duplicate(" ", width + 3))

  defp source(%{at: nil}), do: {[], 2}

  defp source(%{at: {file, line}} = mistake) do
    case find(mistake) do
      nil ->
        {["  --> #{place({file, line})}"], 2}

      {first, line, column, word} ->
        width = line |> to_string() |> String.length() |> max(2)
        pad = String.duplicate(" ", width)
        number = &String.pad_leading(to_string(&1), width)
        {declared, code} = {elem(first, 0), elem(first, 1)}

        # the declaration itself, when what is wrong stands further down in it
        above =
          cond do
            declared == line -> []
            declared == line - 1 -> ["#{number.(declared)} | #{code}"]
            true -> ["#{number.(declared)} | #{code}", "#{pad} | ..."]
          end

        text = file |> lines() |> Enum.at(line - 1)
        under = String.duplicate(" ", column - 1) <> String.duplicate("^", String.length(word))

        {["#{pad} --> #{file}:#{line}:#{column}", "#{pad} |"] ++
           above ++ ["#{number.(line)} | #{text}", "#{pad} | #{under}"], width}
    end
  end

  # {the declaration's line, the line, the column, the word}
  defp find(%{at: {file, line}, words: words}) do
    case lines(file) do
      [] ->
        nil

      all ->
        declared = all |> Enum.drop(line - 1) |> declaration() |> Enum.with_index(line)

        found =
          Enum.find_value(declared, fn {text, n} ->
            Enum.find_value(words, fn word ->
              if column = column(text, word), do: {n, column, word}
            end)
          end)

        with [{text, _} | _] <- declared do
          {n, column, word} = found || {line, column(text, ~r/\S/) || 1, String.trim(text)}
          {{line, text}, n, column, word}
        else
          [] -> nil
        end
    end
  end

  # its first line and those that are deeper: the next declaration begins where this one did
  defp declaration([]), do: []

  defp declaration([first | rest]) do
    depth = depth(first)
    [first | rest |> Enum.take(@most) |> Enum.take_while(&(blank?(&1) or depth(&1) > depth))]
  end

  defp depth(text), do: String.length(text) - String.length(String.trim_leading(text))
  defp blank?(text), do: String.trim(text) == ""

  defp column(text, word) when is_binary(word),
    do: column(text, ~r/(?<![\w:.])#{Regex.escape(word)}(?!\w)/u)

  defp column(text, regex) do
    case Regex.run(regex, text, return: :index) do
      [{at, _}] -> (text |> binary_part(0, at) |> String.length()) + 1
      nil -> nil
    end
  end

  defp lines(file) do
    case File.read(file) do
      {:ok, text} -> String.split(text, "\n")
      _ -> []
    end
  end
end
