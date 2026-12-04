defmodule Autogenesis.EventLanguageTest do
  @moduledoc """
  THE EVENT'S LANGUAGE (owner, Sep 20 2026).

  A recorded FACT, not a setting. The copy on a page is literal strings in the
  AST, so once the model writes a Spanish page it IS Spanish and nothing at
  render time translates anything — which means this column buys nothing for
  the first generation and everything for what comes after: a later edit
  arrives in whatever language the host is typing in that day, and the doctrine
  used to anchor copy to the language of the REQUEST.

  So what is pinned here is the thing that was actually broken: a page keeps
  its language across edits, and nothing claims a language nobody declared.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Sandbox.Build

  defp language(attrs) do
    %Build{}
    |> Build.details_changeset(attrs)
    |> Ecto.Changeset.apply_changes()
    |> Map.get(:language)
  end

  describe "what gets recorded" do
    test "a code, a name and a native name all land on the same code" do
      # Whatever the model answers with — and the one normalizer it shares
      # with users.content_language decides, so a code on a person and a code
      # on an event are the same kind of thing.
      for v <- ["es", "ES", "Spanish", "Español", "es-MX"] do
        assert language(%{"language" => v}) == "es", "#{v} should have been es"
      end
    end

    test "nothing recorded stays nothing — nil is not 'en'" do
      # NOT backfilled to English. nil means nobody has observed a language,
      # which is true of every event made before this existed. A column that
      # claimed "en" for all of them would be asserting something no model and
      # no host ever said.
      assert language(%{}) == nil
    end

    test "the owner can clear it back to nothing" do
      built = %Build{language: "es"}

      cleared =
        built
        |> Build.details_changeset(%{"language" => ""})
        |> Ecto.Changeset.apply_changes()

      assert cleared.language == nil
    end

    test "an unrecognised language is English rather than a refusal" do
      # `Language.normalize/1` answers "en" for anything it cannot place, and
      # a build that refused to save because a model said "Klingon" would be a
      # worse outcome than a page in English.
      assert language(%{"language" => "Klingon"}) == "en"
    end
  end

  describe "what the builder is told" do
    test "nothing at all for an English page, which is nearly all of them" do
      # A note saying "write it in English" is words spent on every build the
      # platform runs, to repeat what the doctrine already says by default.
      assert Autogenesis.AI.__language_note__(nil) == ""
      assert Autogenesis.AI.__language_note__("") == ""
      assert Autogenesis.AI.__language_note__("en") == ""
    end

    test "and a rule that outranks the request for a page that is not" do
      note = Autogenesis.AI.__language_note__("es")

      assert note =~ "Spanish"
      assert note =~ "es"

      # THE POINT OF THE WHOLE COLUMN: an English "add a schedule" against a
      # Spanish page must not add an English section.
      assert note =~ "PAGE'S LANGUAGE WINS"

      # And the tree itself stays English — translating a "type" value or a
      # $state path would break the page rather than localize it.
      assert note =~ "AST itself stays English"
    end

    test "every supported language can be named, not just the ones I thought of" do
      # The note prints the language's NAME, looked up from the same table the
      # settings picker reads. A code with no entry would print bare, which is
      # worse than useless in a prompt — so this walks all of them.
      for %{code: code, label: label} <- Autogenesis.Language.all(), code != "en" do
        assert Autogenesis.AI.__language_note__(code) =~ label,
               "#{code} did not name itself in the note"
      end
    end
  end
end
