defmodule AutogenesisWeb.InvitePreviewTest do
  @moduledoc """
  UX-AUDIT-3 L1 — an invitation previews as the EVENT.

  A per-person link to an invite-only event unfurled as the Mimi brand card,
  because the no-leak rule read the build's visibility alone. A link carrying
  a live invitation code for that event is addressed to somebody allowed to
  see it, so it gets the event's card; the same link without the code, or
  with somebody else's, still gets the brand card. Mirrored on the code.
  """
  use ExUnit.Case

  import Phoenix.ConnTest

  alias Autogenesis.{Participants, Repo, Sandbox}

  @endpoint AutogenesisWeb.Endpoint
  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "preview-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    {:ok, build} =
      Sandbox.create_build(%{prompt: "wine dinner", raw_code: @ast, owner_id: owner.id, title: "Wine dinner", visibility: "private"})

    {:ok, p} = Participants.invite_by_email(build.id, "guest-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com", "Ana")
    %{build: build, code: p.claim_code}
  end

  test "a live invitation code previews the event, and opens the invitation", %{build: build, code: code} do
    html = build_conn() |> get("/share/e/#{build.id}?invite=#{code}") |> html_response(200)

    assert html =~ "Wine dinner"
    assert html =~ "?invite=#{code}"
  end

  # UX-AUDIT-4 M3: a person who lands on the preview from an email's answer
  # button still arrives with their code AND the answer they tapped.
  test "the email's answer rides the click-through with the code", %{build: build, code: code} do
    html = build_conn() |> get("/share/e/#{build.id}?invite=#{code}&answer=maybe") |> html_response(200)
    assert html =~ "?invite=#{code}&amp;answer=maybe" or html =~ "?invite=#{code}&answer=maybe"
  end

  test "an answer outside the three is dropped, and never travels without a code", %{build: build, code: code} do
    html = build_conn() |> get("/share/e/#{build.id}?invite=#{code}&answer=yes_everyone") |> html_response(200)
    refute html =~ "answer="
    html = build_conn() |> get("/share/e/#{build.id}?answer=going") |> html_response(200)
    refute html =~ "answer="
  end

  test "the same link without a code, or with a wrong one, is the brand card", %{build: build} do
    for q <- ["", "?invite=NOTACODE"] do
      html = build_conn() |> get("/share/e/#{build.id}#{q}") |> html_response(200)
      refute html =~ "Wine dinner", q
    end
  end
end
