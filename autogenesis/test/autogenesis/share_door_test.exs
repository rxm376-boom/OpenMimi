defmodule Autogenesis.ShareDoorTest do
  @moduledoc """
  PRODUCT-FLOW "What we found" – the share link's secret could be read off a
  guessable event number. The crawler share doors (`/e/<id>`, a slug host, a
  handle path, `/share/card/<id>.png`, `/share/ics/<id>.ics`) all decide
  through `ShareController.share_view/2`. ADDRESS-PLAN: an address (handle
  path, custom address, /e/<token>) is the way in; a bare id never is.
  """
  use ExUnit.Case, async: true

  alias AutogenesisWeb.ShareController

  defp build(visibility), do: %{id: 42, visibility: visibility, share_token: "secret-tok", slug: "bbq"}

  test "an anyone-with-the-link event reached by bare id is exactly an unknown link" do
    assert ShareController.share_view(build("link"), false) == :generic
  end

  test "an anyone-with-the-link event reached by an address is the personalised page" do
    assert ShareController.share_view(build("link"), true) == :token
  end

  test "a row still saying public (never written since the fold) opens nothing" do
    assert ShareController.share_view(build("public"), false) == :generic
    assert ShareController.share_view(build("public"), true) == :generic
  end

  test "private, hidden and unknown are generic whatever was presented" do
    for v <- ~w(private hidden), presented <- [true, false] do
      assert ShareController.share_view(build(v), presented) == :generic, "#{v} #{presented}"
    end

    assert ShareController.share_view(nil, false) == :generic
    assert ShareController.share_view(nil, true) == :generic
  end

  test "the redirect only ever carries the token on the :token view" do
    source = File.read!("lib/autogenesis_web/controllers/share_controller.ex")
    [_, dest] = Regex.run(~r/dest =\s*\n\s*case view do(.*?)\n\s*end/s, source)

    lines = String.split(dest, "\n", trim: true)
    token_lines = Enum.filter(lines, &(&1 =~ "share_token"))
    assert length(token_lines) == 1
    assert hd(token_lines) =~ ":token ->"
  end
end
