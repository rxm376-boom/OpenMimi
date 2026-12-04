defmodule Autogenesis.CreateAudienceTest do
  @moduledoc """
  CREATE-PLAN §15 – Who is back on the create sheet, and Public needs a
  username at that door exactly as at the live visibility switch.

  End to end through `Builds.apply_creation_declarations/3`, the one writer
  both create doors (prompt and gallery) share.
  """
  use ExUnit.Case

  alias Autogenesis.{Accounts, Builds, Repo, Sandbox}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp unique, do: "#{System.os_time(:microsecond)}#{System.unique_integer([:positive])}"

  defp account(username \\ nil) do
    {:ok, user} = Accounts.register_user(%{email: "aud-#{unique()}@example.com"})

    case username do
      nil ->
        user

      name ->
        {:ok, named} = Accounts.set_username(user, name)
        named
    end
  end

  defp event(owner) do
    {:ok, build} = Sandbox.create_build(%{prompt: "picnic", raw_code: nil, owner_id: owner.id, title: "Picnic"})
    build
  end

  defp born(owner, audience) do
    build = event(owner)
    Builds.apply_creation_declarations(build.id, owner.id, declared_audience: audience)
    Sandbox.get_build!(build.id).visibility
  end

  # ADDRESS-PLAN: "public" is an old client's word for the link rung, with or
  # without a username.
  test "a Public declaration is born on the link rung, username or not" do
    owner = account()
    refute Accounts.has_username?(owner)
    assert born(owner, "public") == "link"

    named = account("aud#{System.os_time(:microsecond)}")
    assert Accounts.has_username?(named)
    assert born(named, "public") == "link"
  end

  test "invite-only and link are untouched by the username rule" do
    owner = account()
    assert born(owner, "invite_only") == "private"
    assert born(owner, "link") == "link"
  end

  # CREATE-PLAN §15: the prompt lane's When declares the SHAPE only, so
  # "Repeats" arrives with no cadence and is settled to a vote before the job
  # runs. The weekday in the sentence is intake's to fill.
  describe "Repeats with no weekday picked" do
    defp row(l, p), do: %{lifecycle: l, lifecycle_param: p}

    test "takes the cadence the sentence gave" do
      settled = row("tbd", "recurring")
      assert Autogenesis.AI.effective_lifecycle(settled, {"recurring", nil}, %{lifecycle: "recurring", lifecycle_param: "weekly:thu"}) ==
               {"recurring", "weekly:thu"}
    end

    test "stays a vote when the sentence gave no cadence, or a bad one" do
      settled = row("tbd", "recurring")
      assert Autogenesis.AI.effective_lifecycle(settled, {"recurring", nil}, %{lifecycle: "recurring", lifecycle_param: nil}) ==
               {"tbd", "recurring"}

      assert Autogenesis.AI.effective_lifecycle(settled, {"recurring", nil}, %{lifecycle: "recurring", lifecycle_param: "whenever"}) ==
               {"tbd", "recurring"}
    end

    test "a host who declared the group picks keeps the vote" do
      # Declared tbd, not a cadence-less repeat: the vote was asked for.
      settled = row("tbd", "recurring")
      assert Autogenesis.AI.effective_lifecycle(settled, {"tbd", "recurring"}, %{lifecycle: "recurring", lifecycle_param: "weekly:thu"}) ==
               {"tbd", "recurring"}
    end

    test "a row corrected to something else while intake ran is left alone" do
      assert Autogenesis.AI.effective_lifecycle(row("dated", "2026-10-01"), {"recurring", nil}, %{lifecycle_param: "weekly:thu"}) ==
               {"dated", "2026-10-01"}
    end
  end
end
