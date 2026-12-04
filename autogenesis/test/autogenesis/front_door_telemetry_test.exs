defmodule Autogenesis.FrontDoorTelemetryTest do
  # FRONT-DOOR (Sep 18 2026): the landing's doors and the notification ask
  # report through the client funnel, which drops any name the server does not
  # allow – silently. These are the names the app sends
  # (landing_screen.dart, push_primer_sheet.dart).
  use ExUnit.Case, async: true

  alias Autogenesis.Funnel

  test "the front door's funnel rows are allowed events" do
    for e <- ~w(landing_cta_tapped push_prompt_shown push_prompt_answered),
        do: assert(e in Funnel.events(), e)
  end
end
