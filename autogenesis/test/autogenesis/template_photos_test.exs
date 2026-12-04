defmodule Autogenesis.TemplatePhotosTest do
  use ExUnit.Case
  alias Autogenesis.{Accounts, Motif, Repo, Sandbox, TemplatePhotos, Templates}
  alias Autogenesis.ShareCard.Assets
  alias AutogenesisWeb.{Endpoint, UserChannel}

  test "every shipped template serves unique, credited photos in the gallery and page sizes" do
    summaries = Map.new(Templates.list_summaries(), &{&1["slug"], &1["photo"]})

    results =
      for t <- Templates.corpus() do
        slug = t["slug"]
        %{cover_image: hero, cover_credit: credit} = TemplatePhotos.attrs(slug)
        card = TemplatePhotos.thumbnail(slug)
        if Map.has_key?(summaries, slug), do: assert(summaries[slug] == card)
        assert credit["name"] != ""
        assert String.starts_with?(credit["url"], "https://www.pexels.com/photo/")

        for url <- [card, hero] do
          conn = Endpoint.call(Plug.Test.conn(:get, URI.parse(url).path), [])
          assert conn.status == 200
          assert Plug.Conn.get_resp_header(conn, "content-type") == ["image/jpeg"]
          assert Plug.Conn.get_resp_header(conn, "access-control-allow-origin") == ["*"]
          assert <<255, 216, 255, _::binary>> = conn.resp_body
        end

        hero
      end

    assert length(Enum.uniq(results)) == length(results)
  end

  test "Bowling Night preview, clone and share use the same photo, and Mimi respects later host edits" do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    {:ok, user} = Accounts.register_user(%{email: "template-photo@example.test"})
    slug = "bowling-night"

    {:reply, {:ok, preview}, _} =
      UserChannel.handle_in("preview_template", %{"slug" => slug}, %Phoenix.Socket{})

    assert %{"variant" => "photo", "cover_image" => url} = preview["artwork"]
    {:ok, build} = Sandbox.clone_template_to_build(Templates.get_by_slug(slug), user.id)
    assert Motif.artwork(build)["cover_image"] == url
    assert {:image_cover, "data:image/jpeg;base64," <> _} = Assets.cover_spec(url)
    other = TemplatePhotos.attrs("potluck").cover_image
    build |> Sandbox.Build.motif_changeset(%{cover_image: other}) |> Repo.update!()
    TemplatePhotos.seed(build.id, slug)
    assert Sandbox.get_build!(build.id).cover_image == other

    build
    |> Sandbox.Build.motif_changeset(%{cover_image: nil, motif_variant: nil})
    |> Repo.update!()

    TemplatePhotos.seed(build.id, slug)
    assert Sandbox.get_build!(build.id).cover_image == url
  end
end
