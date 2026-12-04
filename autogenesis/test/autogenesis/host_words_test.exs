defmodule Autogenesis.HostWordsTest do
  @moduledoc """
  THE HOST'S OWN WORDS (owner, Sep 30 2026). Text a host writes with an
  inline editor – the pitch, "what to wear" – lives in a named value
  (`"value": "$state.wear_note"`), not a `_cN` slot. No lane could reach it:
  the Ask box's "make the intro warmer" rewrote a Memories caption and said
  it had done the intro, and "if rain goes over 60%, add a rain jacket to
  what to wear" was refused. Pinned here, both doors:

    * the words lane offers those words, as they read NOW;
    * its change to one is staged as the host's inline edit is;
    * an automation plans it, fires it with no model, and never writes over
      a word the host changed since – it plans again instead.
  """
  use ExUnit.Case

  alias Autogenesis.{AutomationEdit, NodeIdentity, Repo, Sandbox, WordsEdit}

  @ast NodeIdentity.stamp(%{
         "initial_screen" => "home",
         "state" => %{"wear_note" => "Old clothes and gloves.", "pitch" => "Come help clean the beach.", "_c1" => "What to wear"},
         "actions" => %{},
         "screens" => %{
           "home" => %{
             "type" => "Page",
             "children" => [
               %{"type" => "EditInline", "value" => "$state.pitch", "bind" => "$state.pitch", "multiline" => true},
               %{
                 "type" => "Section",
                 "title" => "$state._c1",
                 "children" => [%{"type" => "EditInline", "value" => "$state.wear_note", "bind" => "$state.wear_note"}]
               }
             ]
           }
         }
       })

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)

    on_exit(fn ->
      Application.delete_env(:autogenesis, :tool_call_fixture)
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)
    end)

    :ok
  end

  defp answering(answers) do
    Application.put_env(:autogenesis, :tool_call_fixture, fn tool, _system, _user, _opts ->
      case Map.fetch(answers, tool.name) do
        {:ok, a} when is_function(a, 0) -> {:ok, a.(), %{input_tokens: 0, output_tokens: 0}}
        {:ok, a} -> {:ok, a, %{input_tokens: 0, output_tokens: 0}}
        :error -> {:error, :no_fixture}
      end
    end)
  end

  describe "the words lane" do
    test "offers the host's words as they read now, never a word slot" do
      words = WordsEdit.host_words(@ast, %{"wear_note" => "Wellies, it's muddy."}) |> Map.new()
      assert words == %{"pitch" => "Come help clean the beach.", "wear_note" => "Wellies, it's muddy."}
    end

    test "a change to one is handed over as the host's inline edit" do
      Process.delete(:gen_word_overrides)
      answering(%{"page_words" => %{"copy" => %{"pitch" => "Come and help us clean the beach – bring a friend."}, "summary" => "Warmed up the intro."}})

      assert {:ok, _json, "Warmed up the intro."} = WordsEdit.attempt(Jason.encode!(@ast), "make the intro warmer")
      assert Process.get(:gen_word_overrides) == %{"pitch" => "Come and help us clean the beach – bring a friend."}
    end
  end

  describe "the Ask box, through the real pipeline" do
    test "the new intro is staged as the host's edit, and the ask's Undo takes it back" do
      {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "hwa-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})
      {:ok, build} = Sandbox.create_build(%{prompt: "cleanup", raw_code: Jason.encode!(@ast), owner_id: owner.id, title: "Beach Clean-up"})
      Autogenesis.Builds.Draft.start(build.id)

      Application.put_env(:autogenesis, :intake_fixture, fn :evolve, _prompt, _opts -> %{"decision" => "proceed", "edit_scope" => "words"} end)
      on_exit(fn -> Application.delete_env(:autogenesis, :intake_fixture) end)
      answering(%{"page_words" => %{"copy" => %{"pitch" => "Come and help us clean the beach – bring a friend."}, "summary" => "Warmed up the intro."}})

      token = "hw-#{System.unique_integer([:positive])}"

      assert :ok =
               Autogenesis.Builds.run_evolution(
                 %{"build_id" => build.id, "prompt" => "make the intro warmer", "draft" => true, "audience" => "internal", "ask" => token, "actor_id" => owner.id},
                 1,
                 1
               )

      staged = Autogenesis.Builds.Draft.get(build.id)["state_overrides"] || %{}
      assert staged["pitch"] == "Come and help us clean the beach – bring a friend."

      assert {:ok, _, _} = Autogenesis.Builds.Draft.undo_ask(build.id, token)
      refute Map.has_key?(Autogenesis.Builds.Draft.get(build.id)["state_overrides"] || %{}, "pitch")
    end
  end

  describe "an automation" do
    setup do
      {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "hw-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})
      {:ok, build} = Sandbox.create_build(%{prompt: "cleanup", raw_code: Jason.encode!(@ast), owner_id: owner.id, title: "Beach Clean-up"})
      %{build: Sandbox.get_build!(build.id)}
    end

    defp lanes(new_words) do
      answering(%{
        "targeted_edits" => %{"decision" => "escalate", "summary" => "That is the host's own note."},
        "page_words" => %{"copy" => %{"wear_note" => new_words}, "summary" => "Added a rain jacket to what to wear."}
      })
    end

    defp live(build), do: Sandbox.Store.get_raw(build.id, "app_state", %{}) || %{}

    test "plans the host's words, and the fire writes them with no model", %{build: build} do
      lanes("Old clothes, gloves and a rain jacket.")
      assert {:ok, %{"lane" => "words", "was" => %{"wear_note" => "Old clothes and gloves."}} = plan} = AutomationEdit.plan(build, "add a rain jacket to what to wear")

      id = AutomationEdit.save(build.id, plan)
      Application.delete_env(:autogenesis, :tool_call_fixture)

      assert :ok = AutomationEdit.run(build.id, id)
      assert live(build)["wear_note"] == "Old clothes, gloves and a rain jacket."
    end

    test "never writes over words the host changed since – it plans again", %{build: build} do
      lanes("Old clothes, gloves and a rain jacket.")
      {:ok, plan} = AutomationEdit.plan(build, "add a rain jacket to what to wear")
      id = AutomationEdit.save(build.id, plan)

      # The host rewrites the line after setting the automation up.
      {:ok, _} = Autogenesis.Builds.StateServer.update(build.id, fn s -> ns = Map.put(s, "wear_note", "Wellies, it's muddy."); {ns, ns} end)

      lanes("Wellies – it's muddy – and a rain jacket.")
      assert {:reconciled, %{"lane" => "words"}} = AutomationEdit.run(build.id, id)
      assert live(build)["wear_note"] == "Wellies – it's muddy – and a rain jacket."
    end
  end
end
