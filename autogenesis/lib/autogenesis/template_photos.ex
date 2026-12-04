defmodule Autogenesis.TemplatePhotos do
  @moduledoc """
  Licensed Pexels photographs for Mimi's built-in occasions.
  priv/template_photos.json records each photographer and original source.
  Both crops ship with the release under the Pexels License (https://www.pexels.com/license/).
  """
  import Ecto.Query
  alias Autogenesis.{Repo, Sandbox.Build}
  alias AutogenesisWeb.Endpoint

  @manifest Path.expand("../../priv/template_photos.json", __DIR__)
  @external_resource @manifest
  @photos @manifest |> File.read!() |> Jason.decode!()
  @by_file Map.new(@photos, fn {_slug, photo} -> {photo["id"] <> "-hero.jpg", photo} end)
  @prefix "/api/v1/public/template-photos/"
  @ratio 1200 / 675

  def thumbnail(slug) do
    if photo = @photos[slug], do: url(photo, "-card.jpg")
  end

  def attrs(slug) do
    case @photos[slug] do
      nil ->
        %{}

      photo ->
        %{
          cover_image: url(photo, "-hero.jpg"),
          cover_credit: credit(photo),
          cover_ratio: @ratio,
          motif_variant: "photo"
        }
    end
  end

  def for_cover(url) when is_binary(url) do
    file = Path.basename(url)

    with %{} = photo <- @by_file[file], true <- url == url(photo, "-hero.jpg") do
      %{
        ratio: @ratio,
        credit: credit(photo),
        path: Application.app_dir(:autogenesis, "priv/template_photos/" <> file)
      }
    else
      _ -> nil
    end
  end

  def for_cover(_), do: nil

  # Generation can finish after the host has already chosen their own cover.
  def seed(id, slug) when is_integer(id) do
    case attrs(slug) do
      %{cover_image: _} = attrs ->
        from(b in Build, where: b.id == ^id and is_nil(b.cover_image) and is_nil(b.motif_variant))
        |> Repo.update_all(set: Map.to_list(attrs))

      _ ->
        :ok
    end
  end

  def seed(_, _), do: :ok

  defp credit(photo),
    do: %{"name" => photo["name"], "provider" => "pexels", "url" => photo["source"]}

  defp url(photo, suffix), do: Endpoint.url() <> @prefix <> photo["id"] <> suffix
end
