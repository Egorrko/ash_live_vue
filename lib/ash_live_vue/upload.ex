defmodule AshLiveVue.Upload do
  @moduledoc """
  A file the person picks (`upload` of `AshLiveVue`): an upload of LiveView with nothing to handle.

      upload :file, accept: ~w(.csv .txt), max_file_size: 50_000_000
      act :import, Import, :create, files: [:file]

  The options are those of `Phoenix.LiveView.allow_upload/3`; a file is sent as soon as it is
  picked, unless `auto_upload: false`. The input stands in the `render`, and the screen gets the state of LiveView:

      <AshLiveVue.Upload.input upload={@uploads.file} />
      <.vue v-component="Import" upload={@uploads.file} />

  In Vue `useUpload(() => props.upload)` gives `pick()`, `cancel()`, the `entry` with its progress,
  its `state` (`"none" "sending" "ready" "refused"`) and the codes of its `errors`.

  An act with `files: [:file]` gets the file in the argument `file` of its action, a
  `Plug.Upload` (a list of them for an `{:array, _}`). The argument is `public?: false`: a path
  from the page would open any file of the server. A refused act leaves the file picked, a
  success takes it off. With no file, or while it is still on its way, the act is refused with
  `AshLiveVue.NoFile`; an argument that may be nil is left out when nothing was picked.
  """
  @behaviour AshLiveVue.Kind

  use Phoenix.Component

  import Phoenix.LiveView,
    only: [
      allow_upload: 3,
      cancel_upload: 3,
      consume_uploaded_entries: 3,
      uploaded_entries: 2
    ]

  alias AshLiveVue.{Act, NoFile}

  @impl true
  def init(name, opts, socket) do
    allow_upload(socket, name, opts |> Keyword.delete(:on) |> Keyword.put_new(:auto_upload, true))
  end

  @impl true
  def read(_name, _opts, _keys, socket), do: socket

  @impl true
  def info(_name, _opts, _message, _socket), do: :other

  @impl true
  def event(name, _opts, %{"cancel" => asked}, socket) do
    refs = for e <- socket.assigns.uploads[name].entries, asked in [true, e.ref], do: e.ref
    {%{ok: true}, Enum.reduce(refs, socket, &cancel_upload(&2, name, &1))}
  end

  def event(_name, _opts, _payload, socket),
    do: {%{ok: false, code: "bad_event", error: ""}, socket}

  @doc "The file input of an upload, unseen: `pick()` of the page opens it."
  attr(:upload, :any, required: true)

  def input(assigns) do
    ~H"""
    <form id={"upload-#{@upload.name}"} hidden phx-change="ash" phx-submit="ash">
      <.live_file_input upload={@upload} />
    </form>
    """
  end

  @doc false
  # the act with the picked files among its inputs
  def fill(%{opts: opts} = act, socket) do
    files = Enum.map(opts[:files] || [], &{argument(act, &1), uploaded_entries(socket, &1)})

    missing =
      Enum.find(files, fn {arg, {done, sending}} ->
        sending != [] or (done == [] and not arg.allow_nil?)
      end)

    case {files, missing} do
      {[], _} ->
        {:ok, act}

      {_, {_arg, {_done, sending}}} ->
        {:error, %NoFile{sending?: sending != []}}

      {_, nil} ->
        given = for {arg, {[_ | _], _}} <- files, into: %{}, do: {arg.name, picked(socket, arg)}
        {:ok, give(act, given)}
    end
  end

  @doc false
  # the act with these files, name of the argument -> `Plug.Upload`
  def give(act, files) when files == %{}, do: act

  def give(%{opts: opts} = act, files) do
    add = opts[:add] || fn _assigns -> %{} end
    # nil: nothing to act on
    with_files = fn assigns -> if more = add.(assigns), do: Map.merge(more, files) end
    %{act | opts: Keyword.put(opts, :add, with_files)}
  end

  # read, not taken: the file is there for another try when the act is refused
  defp picked(socket, arg) do
    files =
      consume_uploaded_entries(socket, arg.name, fn %{path: path}, entry ->
        file = %Plug.Upload{
          path: path,
          filename: entry.client_name,
          content_type: entry.client_type
        }

        {:postpone, file}
      end)

    if match?({:array, _}, arg.type), do: files, else: hd(files)
  end

  @doc false
  def take(socket, %{opts: opts}) do
    for name <- opts[:files] || [],
        do: consume_uploaded_entries(socket, name, fn _, _ -> {:ok, nil} end)

    :ok
  end

  @doc false
  def argument(act, name) do
    Enum.find(Act.action(act).arguments, &(&1.name == name)) ||
      raise ArgumentError, "act #{inspect(act.name)}: no argument #{inspect(name)} for its file"
  end
end
