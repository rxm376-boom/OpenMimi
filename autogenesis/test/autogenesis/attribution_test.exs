defmodule Autogenesis.AttributionTest do
  @moduledoc """
  WHO WROTE THIS — the tag a guest sees when the words are Mimi's.

  Her rule and the reason for it: the manager exists so the HOST does not have
  to be the nagger, and a message that reads as the host leaves them wearing
  exactly that. So attribution follows AUTHORSHIP, not who pressed send.

  The default is the load-bearing half. An untagged path reads as it always
  has; a wrongly tagged one puts Mimi's name on a sentence a person typed,
  which is a false statement to a guest rather than a missing one.
  """
  use ExUnit.Case

  alias Autogenesis.{Attribution, Repo, Sandbox}

  @ast "{\"initial_screen\": \"home\", \"screens\": {\"home\": {\"type\": \"Page\", \"children\": []}}, \"state\": {}}"

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  describe "without a host to name" do
    test "the tag still says who is talking" do
      assert Attribution.line(%{}) == "Mimi"
      assert Attribution.stamp("bring water", "mimi", %{}) == "Mimi: bring water"
    end
  end

  describe "the default is silence" do
    test "an undeclared path is untouched" do
      assert Attribution.stamp("bring water", nil, %{}) == "bring water"
    end

    test "the host's own words are untouched" do
      assert Attribution.stamp("bring water", "host", %{}) == "bring water"
      assert Attribution.stamp("bring water", "", %{}) == "bring water"
      assert Attribution.stamp("bring water", true, %{}) == "bring water"
    end

    test "an empty message is never turned into a tag" do
      # A tag on its own IS a message. The executor guards this too; the module
      # refuses on its own rather than trusting the one caller that checks.
      assert Attribution.stamp("", "mimi", %{}) == ""
    end

    test "a non-string is returned as it came" do
      assert Attribution.stamp(nil, "mimi", %{}) == nil
      assert Attribution.stamp(%{}, "mimi", %{}) == %{}
    end
  end

  describe "with a real host" do
    setup do
      {:ok, user} =
        Autogenesis.Accounts.register_user(%{
          email:
            "attrib-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
        })

      {:ok, build} =
        Sandbox.create_build(%{
          prompt: "bowling",
          raw_code: @ast,
          owner_id: user.id,
          title: "Bowling Night"
        })

      %{build: build, user: user}
    end

    test "the tag names the host, and the words follow it", %{build: build} do
      tag = Attribution.line(build)
      assert String.starts_with?(tag, "Mimi, for ")

      assert Attribution.stamp("bring cash for the lanes", "mimi", build) ==
               tag <> ": bring cash for the lanes"
    end

    test "it is a PREFIX, because a push truncates from the end", %{build: build} do
      # Notifications.dispatch(:push, ...) uses the message as the push TITLE.
      # A sign-off would be the first thing a device cuts, so the one line that
      # says who is talking would be the line nobody reads.
      out = Attribution.stamp("bring cash", "mimi", build)
      assert String.starts_with?(out, "Mimi, for ")
    end

    test "stamping twice does not tag twice", %{build: build} do
      once = Attribution.stamp("bring cash", "mimi", build)
      assert Attribution.stamp(once, "mimi", build) == once
    end

    test "a build id resolves the same host as the build itself", %{build: build} do
      assert Attribution.line(build.id) == Attribution.line(build)
    end
  end

  # ==========================================================================
  # WHO DECLARES IT — every path that fans out to an audience
  # ==========================================================================
  #
  # HER RULE, Sep 10 2026: attribution goes by WHO SENT IT. If Mimi sent the
  # message it carries Mimi's signature, whether a host tapped a suggested
  # action or it ran by itself; a message the host wrote and sent — a blast
  # they typed, a line in the group chat — carries nothing.
  #
  # `stamp/3` is tested above. What is pinned HERE is that every fan-out has
  # DECIDED, because the default is silence: a path that forgets to declare
  # does not fail, it just quietly hands a guest Mimi's words wearing the
  # host's name, and nothing anywhere looks wrong.
  @producers [
    {"announce", "lib/autogenesis/announce.ex"},
    {"auto_chase", "lib/autogenesis/auto_chase.ex"},
    {"care", "lib/autogenesis/care.ex"},
    {"manager", "lib/autogenesis/manager.ex"},
    {"the lifecycle sweeper", "lib/autogenesis/workers/lifecycle_sweeper.ex"},
    {"an automation", "lib/autogenesis/automation_router.ex"},
    {"the blast composer", "lib/autogenesis_web/channels/build_channel.ex"}
  ]

  describe "every fan-out has decided" do
    test "every notify_all producer declares who wrote it" do
      missing =
        Enum.filter(@producers, fn {_label, path} ->
          src = Autogenesis.SourceText.read!(path)

          String.contains?(src, ~s|"type" => "notify_all"|) and
            not String.contains?(src, ~s|"written_by"|)
        end)
        |> Enum.map(fn {label, _} -> label end)

      assert missing == [],
             "these fan out to an audience and never say whose words they are: #{inspect(missing)}"
    end

    test "an automation's announcement is Mimi's, because the model wrote the sentence" do
      # The host said what they wanted watched. The MODEL wrote what goes out;
      # the host reads it on the Watch row, but the sentence is still Mimi's.
      src = Autogenesis.SourceText.read!("lib/autogenesis/automation_router.ex")

      block =
        src
        |> String.split(~s|"type" => "notify_all",|)
        |> Enum.at(1)
        |> String.slice(0, 1200)

      assert block =~ ~s|"written_by" => "mimi"|
    end

    test "a message to ONE person is not tagged" do
      # `notify` reaches the caller, the owner or a named id — nearly always
      # the automation's own setter telling themselves something. The
      # signature is for a guest, and on a note to yourself it is noise.
      src = Autogenesis.SourceText.read!("lib/autogenesis/automation_router.ex")

      block =
        src
        |> String.split(~s|"type" => "notify", "message" => clean_message|)
        |> Enum.at(1)
        |> String.slice(0, 200)

      refute block =~ "written_by"
    end
  end
end
