defmodule Autogenesis.CurrencyTest do
  @moduledoc """
  ONE NUMBER, ONE CURRENCY.

  The same money could read two ways: the pulse, the desk and the share card
  format a target in the EVENT's currency (`Autogenesis.Money`) while a bare
  "| currency" pipe on the page formatted it in the VIEWER's. Underneath that,
  the event's currency was a fiction — all three clients sent a hardcoded
  "USD" beside a cost, so `$context.event.currency` was only ever "" or "USD"
  and a host in London got a "$" on their own page.

  Both halves are here: the stamp (the platform derives the currency from the
  host's own locale, through the table `$context.caller_currency` already comes
  from) and the contract (the doctrine's formatter line, the renderer, and the
  three clients that must not guess again).
  """
  use ExUnit.Case

  alias Autogenesis.{Accounts, Repo, Sandbox}

  @raw ~s({"initial_screen":"home","state":{},"actions":{},) <>
         ~s("screens":{"home":{"type":"Page","children":[]}}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp owner(locale \\ nil) do
    {:ok, u} =
      Accounts.register_user(%{
        email: "cur-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    if locale, do: u |> Ecto.Changeset.change(locale: locale) |> Repo.update!(), else: u
  end

  defp event(user) do
    {:ok, b} =
      Sandbox.create_build(%{
        prompt: "x",
        raw_code: @raw,
        owner_id: user.id,
        title: "T",
        icon: "x"
      })

    b
  end

  describe "whose money it is" do
    test "a cost with no currency takes the OWNER's, derived from their locale" do
      b = event(owner("en-GB"))
      {:ok, b} = Sandbox.set_event_details(b.id, %{"cost_per_person" => "12"})
      assert b.cost_currency == "GBP"
    end

    test "and a euro country lands on EUR, not its own code" do
      b = event(owner("fr-FR"))
      {:ok, b} = Sandbox.set_event_details(b.id, %{"cost_per_person" => "12"})
      assert b.cost_currency == "EUR"
    end

    # REVERSED Sep 2026, and the reason is in the other kind of goal. A COST is
    # money; a TARGET is not necessarily — `amount` is the outcome kind for every
    # quantity the platform counts, so a running club typing 1000 for a thousand
    # MILES was itself the signal that stamped a currency and turned their number
    # into "$1,000" on the rail, the desk and the public share card. A route-test
    # build found it. An event that charges money still stamps from its cost, and
    # a goal with no cost keeps Money.format/2's honest no-symbol number.
    test "a target alone is NOT a money signal" do
      b = event(owner("en-CA"))
      {:ok, b} = Sandbox.set_event_details(b.id, %{"outcome_target" => "2000"})
      assert b.cost_currency in [nil, ""]
    end

    test "but a cost on the same event still stamps, target and all" do
      b = event(owner("en-CA"))

      {:ok, b} =
        Sandbox.set_event_details(b.id, %{"outcome_target" => "2000", "cost_per_person" => "5"})

      assert b.cost_currency == "CAD"
    end

    test "an explicit code always wins" do
      b = event(owner("en-GB"))

      {:ok, b} =
        Sandbox.set_event_details(b.id, %{"cost_per_person" => "12", "cost_currency" => "JPY"})

      assert b.cost_currency == "JPY"
    end

    test "and an event that already has one is never re-denominated" do
      # The rule that keeps a co-host in Paris from moving a New York event's
      # money, and keeps every event made before this change on USD.
      b = event(owner("en-GB"))
      {:ok, b} = Sandbox.set_event_details(b.id, %{"cost_currency" => "USD"})
      {:ok, b} = Sandbox.set_event_details(b.id, %{"cost_per_person" => "12"})
      assert b.cost_currency == "USD"
    end

    test "no locale signal at all stamps NOTHING, and that is Money's own rule" do
      # A guessed symbol is not a smaller error than no symbol — it is a wrong
      # fact about money. With nothing to go on, Money prints the number.
      b = event(owner())
      {:ok, b} = Sandbox.set_event_details(b.id, %{"cost_per_person" => "12"})
      assert b.cost_currency in [nil, ""]
      assert Autogenesis.Money.format(1240, b.cost_currency) == "1,240"
    end

    test "the caller's device tag stands in when the owner stored no locale" do
      # Passed only by the doors where the caller IS the owner: the two
      # creation lanes, and the details sheet when the owner is the one editing.
      b = event(owner())

      {:ok, b} =
        Sandbox.set_event_details(b.id, %{"cost_per_person" => "12"}, owner_locale: "en-AU")

      assert b.cost_currency == "AUD"
    end

    test "a stored locale beats the device tag, because it is the preference" do
      b = event(owner("en-GB"))

      {:ok, b} =
        Sandbox.set_event_details(b.id, %{"cost_per_person" => "12"}, owner_locale: "en-AU")

      assert b.cost_currency == "GBP"
    end

    test "an edit that carries no money stamps nothing" do
      b = event(owner("en-GB"))
      {:ok, b} = Sandbox.set_event_details(b.id, %{"capacity" => 8})
      assert b.cost_currency in [nil, ""]
    end
  end

  describe "the contract, so the two sides cannot drift again" do
    @dart_root Path.expand("../../../autogenesis_frontend/lib", __DIR__)

    test "the doctrine's formatter line says the EVENT's, and the renderer does it" do
      {_, _, blurb} =
        Enum.find(Autogenesis.ComponentReference.formatter_args(), &(elem(&1, 0) == "currency"))

      assert blurb =~ "EVENT'S OWN CURRENCY"

      resolver = Path.join(@dart_root, "renderer/state_resolver.dart")

      if File.exists?(resolver) do
        src = Autogenesis.SourceText.read!(resolver)

        assert src =~ "eventCurrency ?? defaultCurrency",
               "the doctrine promises the event's currency and the pipe does not use it"
      end
    end

    test "and no client hardcodes a currency any more" do
      # THE DEFECT WAS THREE COPIES of `'cost_currency': 'USD'`, in three
      # files, which is why "the event's currency" meant nothing outside the
      # US. The only literal a client may still send is the CLEAR ("").
      for rel <- [
            "ui/create_app_dialog.dart",
            "ui/miniapp_screen.dart",
            "widgets/event_details_sheet.dart"
          ] do
        path = Path.join(@dart_root, rel)

        if File.exists?(path) do
          src = Autogenesis.SourceText.read!(path)

          refute src =~ ~r/'cost_currency':\s*'[A-Z]{3}'/,
                 "#{rel} hardcodes a currency — the server stamps it from the host's locale"
        end
      end
    end
  end
end
