defmodule Autogenesis.DeclaredThemeTest do
  @moduledoc """
  The host's own theme from the wait screen: declared before the page exists,
  laid over generation's theme token by token, and written into a page that
  already has one.
  """
  use ExUnit.Case

  alias Autogenesis.{DeclaredTheme, Sandbox}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual) end)
    :ok
  end

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp event(raw) do
    {:ok, user} = Autogenesis.Accounts.register_user(%{email: "theme-#{unique()}@example.com"})
    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: raw, owner_id: user.id, title: "Picnic"})
    build
  end

  @generated Jason.encode!(%{
               "theme" => %{"font" => "geometric", "accent" => "#4F46E5", "mode" => "light"},
               "screens" => %{"home" => %{"type" => "Page", "children" => []}}
             })

  test "picks made while the page is being written win over generation's, token by token" do
    build = event(nil)

    {:ok, effective} = DeclaredTheme.declare(build.id, %{"font" => "playful"})
    assert effective["font"] == "playful"
    assert Sandbox.get_build!(build.id).raw_code == nil

    out = DeclaredTheme.apply_generated(build.id, @generated) |> Jason.decode!()
    assert out["theme"]["font"] == "playful"
    # Untouched tokens stay Mimi's.
    assert out["theme"]["accent"] == "#4F46E5"
  end

  test "a pick after the page exists restyles the page itself" do
    build = event(@generated)

    {:ok, _} = DeclaredTheme.declare(build.id, %{"mode" => "dark", "accent" => "#DC2626"})
    theme = Sandbox.get_build!(build.id).raw_code |> Jason.decode!() |> Map.fetch!("theme")

    assert theme["mode"] == "dark"
    assert theme["accent"] == "#DC2626"
    assert theme["font"] == "geometric"
  end

  test "values outside the closed sets never reach the page" do
    build = event(@generated)

    {:ok, _} = DeclaredTheme.declare(build.id, %{"font" => "<script>x", "accent" => "red; x", "style" => "soft"})
    declared = DeclaredTheme.get(build.id)

    refute declared["accent"] == "red; x"
    refute declared["font"] == "<script>x"
    assert declared["style"] == "soft"
  end

  # FONT IS THE ONE OPEN TOKEN (owner, Sep 20 2026). Every other theme key is a
  # closed set and the test above still holds them to it; `font` takes any real
  # family, because the ten are PAIRINGS and a host who wants Pacifico was
  # getting a neutral sans and no explanation.
  test "a font outside the ten is kept when it is a family name" do
    build = event(@generated)

    {:ok, _} = DeclaredTheme.declare(build.id, %{"font" => "Dancing Script"})
    # Case and spacing intact: the loader is case-sensitive, so a downcased
    # "dancing script" would fetch nothing and fall back silently.
    assert DeclaredTheme.get(build.id)["font"] == "Dancing Script"

    # The pairings still win where they exist — "fraunces" means the editorial
    # PAIRING (Fraunces over IBM Plex), which is the better page than Fraunces
    # set on everything.
    {:ok, _} = DeclaredTheme.declare(build.id, %{"font" => "fraunces"})
    assert DeclaredTheme.get(build.id)["font"] == "editorial"
  end

  test "nothing declared leaves generation's JSON byte-identical" do
    build = event(nil)
    assert DeclaredTheme.apply_generated(build.id, @generated) == @generated
  end
end
