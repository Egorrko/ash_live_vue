defmodule AshLiveVue.EditTest do
  @moduledoc "The form of the page that edits a record (priv/edit.ts), in Node."
  use ExUnit.Case, async: true

  test "the cases of test/support/edit.mjs" do
    {out, code} =
      System.cmd("node", ["--test", "test/support/edit.mjs"], stderr_to_stdout: true)

    assert code == 0, out
  end
end
