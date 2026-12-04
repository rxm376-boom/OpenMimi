defmodule Autogenesis.FunnelVocabularyTest do
  @moduledoc """
  Every funnel name the app or the server sends is one `Funnel.events/0`
  allows. `Funnel.track/2` drops an unknown name without a word, so a pass
  that adds a row and forgets the list ships a funnel that is empty for a
  reason nobody sees.

  Each pass used to pin its own names in its own test. That held the names
  somebody remembered and missed the rest: the Sep 22 walk found sixteen
  being dropped, among them `page_ready` (the number EVENT-PAGE-PLAN §1b is
  measured by) and CREATE-PLAN §16's signed-out create rows. This reads both
  trees instead, so a new `track` call is held the day it is written.

  Literal names only; a name built at run time is not seen here.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Funnel

  @server Path.expand("../../lib", __DIR__)
  @app Path.expand("../../../autogenesis_frontend/lib", __DIR__)

  defp names(dir, glob, regex) do
    Path.join(dir, glob)
    |> Path.wildcard()
    |> Enum.flat_map(fn path ->
      Regex.scan(regex, File.read!(path)) |> Enum.map(fn [_, name] -> {name, path} end)
    end)
  end

  defp dropped(found) do
    found
    |> Enum.reject(fn {name, _} -> name in Funnel.events() end)
    |> Enum.map(fn {name, path} -> "#{name} (#{Path.relative_to(path, Path.expand("../../..", __DIR__))})" end)
    |> Enum.uniq()
  end

  test "every name the server tracks is allowed" do
    found = names(@server, "**/*.ex", ~r/Funnel\.track\(\s*"([a-z0-9_]+)"/)
    assert length(found) > 50, "the scan found almost nothing – the pattern is wrong, not the code"
    assert dropped(found) == []
  end

  test "every name the app tracks is allowed" do
    # `_track(` too: the guest screen reports through its own helper, and
    # `guest_join_retry` was dropped for months because this could not see it.
    found = names(@app, "**/*.dart", ~r/(?:\.track|_track)\(\s*['"]([a-z0-9_]+)['"]/)
    assert length(found) > 50, "the scan found almost nothing – the pattern is wrong, not the code"
    assert dropped(found) == []
  end

  test "the web load measure is allowed from a guest's socket too" do
    # page_ready fires on every web visit, and most of the visits it measures
    # are a signed-out guest opening a link – whose socket only reports
    # Funnel.guest_events/0.
    assert "page_ready" in Funnel.guest_events()
  end
end
