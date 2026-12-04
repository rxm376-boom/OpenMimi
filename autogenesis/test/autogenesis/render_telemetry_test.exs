defmodule Autogenesis.RenderTelemetryTest do
  # RENDER TELEMETRY (Sep 18 2026): a real event failing to draw on a device is
  # reported by the app as `render_failed`. The funnel drops names it does not
  # allow – silently – and guests report through the build channel, which
  # takes only the guest list. Both lists must carry it.
  use ExUnit.Case, async: true

  alias Autogenesis.Funnel

  test "render_failed is allowed for accounts and guests alike" do
    assert "render_failed" in Funnel.events()
    assert "render_failed" in Funnel.guest_events()
  end
end
