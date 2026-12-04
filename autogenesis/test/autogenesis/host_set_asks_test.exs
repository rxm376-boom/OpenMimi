defmodule Autogenesis.HostSetAsksTest do
  @moduledoc """
  A QUESTION THE HOST ANSWERS (owner, Sep 30 2026): a race number, a table, a
  cabin, a pickup time – the host fills it in, each guest sees their own. A
  `private` one ("has this guest paid") stays the hosts' alone. The guest is
  never asked a host-set question, can never write or clear one, and is never
  chased for one.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Asks, AsksValidator}

  @questions Asks.normalize_questions([
               %{"key" => "shirt", "label" => "Shirt size", "kind" => "choice", "options" => ~w(S M L), "required" => true},
               %{"key" => "bib", "label" => "Race number", "kind" => "number", "answered_by" => "host"},
               %{"key" => "paid", "label" => "Paid", "kind" => "yes_no", "answered_by" => "host", "private" => true}
             ])

  describe "who each question is for" do
    test "the guest is put only their own questions" do
      assert Enum.map(Asks.for_guest(@questions), & &1["key"]) == ["shirt"]
    end

    test "a guest sees the shown host-set one, never the private one" do
      assert Enum.map(Asks.shown_to_guest(@questions), & &1["key"]) == ["bib"]
      assert Enum.map(Asks.for_host(@questions), & &1["key"]) == ["bib", "paid"]
    end

    test "missing and required ignore host-set questions" do
      assert Asks.missing(%{"shirt" => "M"}, @questions) == []
      assert Asks.missing_required(%{}, @questions) == ["shirt"]
    end

    test "a host-set number runs past a guest's 99" do
      bib = Enum.find(@questions, &(&1["key"] == "bib"))
      assert bib["max"] == 99_999
      assert Asks.normalize_answers(%{"bib" => 1042}, @questions) == %{"bib" => 1042}
    end

    test "private only means something on a host-set question" do
      [q] = Asks.normalize_questions([%{"key" => "x", "label" => "X", "kind" => "text", "private" => true}])
      refute q["private"]
    end
  end

  describe "what a guest gets back" do
    test "their view drops the private answer and keeps the rest" do
      answers = %{"shirt" => "M", "bib" => 142, "paid" => true}
      assert Asks.guest_view(answers, @questions) == %{"shirt" => "M", "bib" => 142}
    end

    test "their own lines name the shown host-set answers they have" do
      assert Asks.yours(%{"bib" => 142, "paid" => false}, @questions) ==
               [%{"key" => "bib", "label" => "Race number", "value" => "142"}]

      assert Asks.yours(%{"shirt" => "M"}, @questions) == []
    end
  end

  describe "a guest's own write" do
    test "cannot set, change or clear a host-set answer" do
      existing = %{"shirt" => "S", "bib" => 142, "paid" => true}
      out = Asks.guest_write(existing, %{"shirt" => "L", "bib" => 1, "paid" => false}, @questions)

      assert out == %{"shirt" => "L", "bib" => 142, "paid" => true}
    end

    test "an empty submission keeps what the host set" do
      assert Asks.guest_write(%{"bib" => 7}, %{}, @questions) == %{"bib" => 7}
    end
  end

  describe "number everyone in order" do
    test "continues after the highest number given, in the order people answered" do
      bib = Enum.find(@questions, &(&1["key"] == "bib"))

      rows = [
        %{member_key: "late", answers: %{}, inserted_at: ~U[2026-10-03 10:00:00Z]},
        %{member_key: "has", answers: %{"bib" => 5}, inserted_at: ~U[2026-10-01 10:00:00Z]},
        %{member_key: "early", answers: %{}, inserted_at: ~U[2026-10-02 10:00:00Z]}
      ]

      assert Asks.number_in_order(rows, bib) == [{"early", 6}, {"late", 7}]
    end

    test "only on a number question" do
      shirt = Enum.find(@questions, &(&1["key"] == "shirt"))
      assert Asks.number_in_order([%{member_key: "a", answers: %{}}], shirt) == []
    end
  end

  describe "the validator" do
    defp errors(asks) do
      ast = %{"screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Rsvp", "asks" => asks}]}}}

      case AsksValidator.validate(ast) do
        :ok -> []
        {:error, errs} -> errs
      end
    end

    test "a host-set question cannot be required" do
      [msg] = errors([%{"key" => "bib", "label" => "Race number", "kind" => "number", "answered_by" => "host", "required" => true}])
      assert msg =~ "cannot be \"required\""
    end

    test "private needs a host-set question" do
      [msg] = errors([%{"key" => "x", "label" => "X", "kind" => "yes_no", "private" => true}])
      assert msg =~ "\"private\" only means something"
    end

    test "a host-set race number may run to 99,999" do
      assert errors([%{"key" => "bib", "label" => "Race number", "kind" => "number", "answered_by" => "host", "max" => 5000}]) == []
    end
  end
end
