defmodule AshLiveVue.TypesTest do
  @moduledoc "Embedded resources and unions: their types in types.ts, and their values on the way."
  use Demo.Case, async: true

  alias AshLiveVue.{Gen, Type}

  @moduletag :tmp_dir

  defmodule Docs do
    use Ash.Resource, domain: Demo.Loose, authorizers: [Ash.Policy.Authorizer]

    actions do
      action :echo, Doc.Options do
        argument :options, Doc.Options, allow_nil?: false
        run fn input, _ -> {:ok, input.arguments.options} end
      end

      action :tree, Doc.Node do
        argument :node, Doc.Node, allow_nil?: false
        run fn input, _ -> {:ok, input.arguments.node} end
      end

      action :size, Doc.Size do
        argument :size, Doc.Size, allow_nil?: false
        run fn input, _ -> {:ok, input.arguments.size} end
      end
    end

    policies do
      policy always() do
        authorize_if always()
      end
    end
  end

  defmodule DocsLive do
    use Phoenix.LiveView
    use AshLiveVue

    act :echo, Docs, :echo
    act :tree, Docs, :tree
    act :size, Docs, :size

    def mount(_, _, socket), do: {:ok, AshLiveVue.load(assign(socket, current_user: nil))}
    def render(assigns), do: ~H"<p></p>"
  end

  import AshLiveVue.Test, only: [act: 3]

  defp types(dir, entries \\ [], screens \\ [DocsLive]) do
    assert Gen.write(screens, dir, entries) == []
    File.read!(Path.join(dir, "types.ts"))
  end

  test "got: every public attribute; sent: what has a default or may be nil is optional", c do
    text = types(c.tmp_dir)

    assert text =~ """
           export type Column = {
             name: string
             sort_by: string | null
             level: Level
             size: Size | null
           }
           export type ColumnInput = {
             name: string
             sort_by?: string | null
             level?: Level
             size?: SizeInput | null
           }
           """

    refute text =~ "secret"
  end

  test "an enum and a map with fields have one declaration, the same type has no Input", c do
    text = types(c.tmp_dir)
    assert text =~ ~s(export type Level = "low" | "high"\n)
    assert text =~ "export type Size = { wide_px: number; tall_px: number | null }\n"
    assert text =~ "export type SizeInput = { wide_px: number; tall_px?: number | null }\n"
    assert text =~ "export type Point = {\n  x: number\n}\n"
    refute text =~ "LevelInput"
    refute text =~ "PointInput"

    names = for [_, name] <- Regex.scan(~r/^export type (\w+)/m, text), do: name
    assert names == Enum.uniq(names)
  end

  test "a union is told apart by its tag; a name of TypeScript gets another word", c do
    text = types(c.tmp_dir)
    assert text =~ ~s(export type Options = Table | { type: "map" } & OptionsMap\n)

    assert text =~
             ~s(export type OptionsInput = { type: "table" } & TableInput | { type: "map" } & OptionsMapInput\n)
  end

  test "a type that leads to itself; a union without tags", c do
    text = types(c.tmp_dir)
    assert text =~ "  below: Branch | null\n"
    assert text =~ "export type Branch = { nodes: Array<Node> }\n"

    assert text =~
             "export type BranchInput = { nodes: Array<NodeInput> }\n"

    assert text =~ "  value: number | string | null\n"
  end

  test "the limits are constants that a page can run", c do
    types(c.tmp_dir)
    File.write!(Path.join(c.tmp_dir, "package.json"), ~s({"type": "module"}))

    File.write!(Path.join(c.tmp_dir, "run.ts"), """
    import { columnLimits, levelLimits, nodeLimits, sizeLimits, tableLimits } from "./types.ts"
    console.log(JSON.stringify([columnLimits, levelLimits, nodeLimits, sizeLimits, tableLimits]))
    """)

    {out, 0} = System.cmd("node", [Path.join(c.tmp_dir, "run.ts")])

    assert [column, level, node, size, table] = Jason.decode!(out)
    assert column == %{"name" => %{"max_length" => 9}, "level" => %{"one_of" => ["low", "high"]}}
    assert level == %{"one_of" => ["low", "high"]}
    assert size == %{"wide_px" => %{"min" => 40, "max" => 1000}}

    assert node == %{
             "title" => %{"max_length" => 200},
             "tags" => %{"max_length" => 2, "items" => %{"max_length" => 5}}
           }

    assert table == %{
             "type" => %{"one_of" => ["table"]},
             "page_size" => %{"min" => 10, "max" => 500},
             "columns" => %{"max_length" => 3}
           }
  end

  test "a client imports the types it names", c do
    types(c.tmp_dir)
    client = File.read!(Path.join(c.tmp_dir, "docs-live.ts"))
    assert client =~ ~s(import type { OptionsInput, Options, NodeInput, Node } from "./types"\n)
    assert client =~ "echo: { input: { options: OptionsInput }; data: Options }"
    # outside a document the keys of an answer are those of the page
    assert client =~ "input: { size: { wide_px: number; tall_px?: number | null } }"
    assert client =~ "data: { widePx: number; tallPx: number | null } }"
  end

  test "`types:`: a type no act names, another name, a type of the page", c do
    text =
      types(
        c.tmp_dir,
        [Doc.Options, {Doc.Column, "Field"}, {Doc.Node, "Leaf"}] ++
          [{Doc.Label, {:ts, "Label", "@/lib/label"}}],
        []
      )

    assert text =~ ~s(import type { Label } from "@/lib/label"\n)
    assert text =~ "  title: Label | null\n"
    assert text =~ "  columns: Array<Field>\n"
    assert text =~ "export const fieldLimits"
    refute text =~ "Column"
  end

  test "nothing to declare, no file; a file that is not needed any more is removed", c do
    types(c.tmp_dir)
    assert Gen.write([], c.tmp_dir) == []
    refute File.exists?(Path.join(c.tmp_dir, "types.ts"))
  end

  test "a mistake in `types:` is told", c do
    told = fn entries ->
      Enum.map_join(Gen.write([], c.tmp_dir, entries), "\n", fn {nil, m} -> m.title end)
    end

    assert told.([Doc.Nood]) =~ "names Doc.Nood, there is no such module"
    assert told.([Demo.Team]) =~ "names Demo.Team, which is no type to declare"
    assert told.([{Doc.Node, "my node"}]) =~ "which is no name of a type"
    assert told.([{Doc.Node, "A"}, {Doc.Column, "A"}]) =~ "types with one name, A"
  end

  test "a document that was got may be sent back", %{conn: conn} do
    {:ok, view, _} = live_isolated(conn, DocsLive)

    sent = %{"type" => "table", "columns" => [%{"name" => "a", "sort_by" => "b"}]}
    assert %{ok: true, data: got} = act(view, :echo, %{options: sent})

    column = %{"name" => "a", "sort_by" => "b", "level" => "low", "size" => nil}
    assert got == %{"type" => "table", "page_size" => 50, "columns" => [column]}
    assert %{ok: true, data: ^got} = act(view, :echo, %{options: got})

    # the member does not keep its tag, the page still gets it
    map = %{"type" => "map", "center" => %{"x" => 3}}
    assert %{ok: true, data: data} = act(view, :echo, %{options: map})
    assert Jason.decode!(Jason.encode!(data)) == map
  end

  test "a value of a union without tags is the value itself", %{conn: conn} do
    {:ok, view, _} = live_isolated(conn, DocsLive)
    leaf = %{"id" => "b", "title" => %{"en" => "B"}}
    node = %{"id" => "a", "value" => 5, "below" => %{"nodes" => [leaf]}}
    assert %{ok: true, data: got} = act(view, :tree, %{node: node})

    empty = %{"below" => nil, "tags" => nil, "title" => nil, "value" => nil}
    below = %{"nodes" => [Map.merge(empty, leaf)]}
    assert got == empty |> Map.merge(node) |> Map.put("below", below)
    assert %{ok: true, data: ^got} = act(view, :tree, %{node: got})
  end

  test "outside a document the keys are as before" do
    assert Type.encode(%{wide_px: 40, tall_px: nil}, Doc.Size, Doc.Size.subtype_constraints()) ==
             %{"widePx" => 40, "tallPx" => nil}
  end
end
