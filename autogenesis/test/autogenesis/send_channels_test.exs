defmodule Autogenesis.SendChannelsTest do
  @moduledoc """
  The pure half of SEND-PLAN §1 – what a list can be reached on, and what a
  chosen set of destinations would actually reach. No database: a host asking
  "how many of these can I text" is arithmetic over rows the picker already
  holds, and it has to be answerable without uploading a device's address book
  to find out.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.SendChannels

  defp person(email, phone) do
    %{}
    |> then(&if(email, do: Map.put(&1, "email", email), else: &1))
    |> then(&if(phone, do: Map.put(&1, "phone", phone), else: &1))
  end

  describe "reach/1" do
    test "counts each destination, and the people who have neither" do
      list = [
        person("a@x.com", "+15550101"),
        person("b@x.com", nil),
        person(nil, "+15550103"),
        person(nil, nil)
      ]

      assert SendChannels.reach(list) == %{total: 4, email: 2, phone: 2, neither: 1}
    end

    test "somebody with both is counted on both, and is not 'neither'" do
      assert SendChannels.reach([person("a@x.com", "+15550101")]) ==
               %{total: 1, email: 1, phone: 1, neither: 0}
    end

    test "blank is not a contact detail" do
      assert SendChannels.reach([person("  ", "")]) == %{total: 1, email: 0, phone: 0, neither: 1}
    end

    test "atom keys read the same as string keys" do
      assert SendChannels.reach([%{email: "a@x.com"}]).email == 1
    end

    test "an empty list, and anything that is not one" do
      assert SendChannels.reach([]) == %{total: 0, email: 0, phone: 0, neither: 0}
      assert SendChannels.reach(nil) == %{total: 0, email: 0, phone: 0, neither: 0}
    end

    test "NO APP SPLIT – the shape cannot carry one" do
      # SEND-PLAN §1: the host is never told who has Mimi installed, by name or
      # as a number. This is the test that fails if somebody helpfully adds
      # "and 12 of these are free pushes" to the count.
      keys = SendChannels.reach([person("a@x.com", "+15550101")]) |> Map.keys() |> Enum.sort()
      assert keys == [:email, :neither, :phone, :total]
    end
  end

  describe "reachable_by/2" do
    setup do
      %{
        list: [
          person("a@x.com", "+15550101"),
          person("b@x.com", nil),
          person(nil, "+15550103"),
          person(nil, nil)
        ]
      }
    end

    test "what a send would actually reach, not what the list holds", %{list: list} do
      assert SendChannels.reachable_by(list, ["email"]) == 2
      assert SendChannels.reachable_by(list, ["phone"]) == 2
      assert SendChannels.reachable_by(list, ["email", "phone"]) == 3
    end

    test "link only reaches nobody, which is an answer and not a failure", %{list: list} do
      assert SendChannels.reachable_by(list, []) == 0
    end

    test "a destination nobody invented is ignored rather than counted", %{list: list} do
      assert SendChannels.reachable_by(list, ["carrier pigeon"]) == 0
      assert SendChannels.reachable_by(list, ["email", "carrier pigeon"]) == 2
    end
  end

  describe "the vocabulary" do
    test "two destinations, and they are destinations rather than transports" do
      # "push" and "sms" are NOT in here on purpose (SEND-PLAN §1): the host
      # picks where a message lands, and the platform picks how it gets there,
      # because the host does not know who has the app and must not be told.
      assert SendChannels.destinations() == ["email", "phone"]
    end
  end
end
