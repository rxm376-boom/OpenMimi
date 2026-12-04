defmodule Autogenesis.TemplateExtrasTest do
  @moduledoc """
  A gallery template's own ideas and messages (owner, Sep 26 2026): written
  once per template, carried onto every copy with no model call, and held to
  the same keepers the live passes use – so a template can never carry an
  idea that left the catalog or a message that lost a fill-in.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  import Phoenix.ConnTest, only: [build_conn: 0, post: 3, json_response: 2]
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Repo, Sandbox, TemplateExtras, Templates, Words}

  describe "the corpus" do
    test "every gallery template carries ideas and messages the keepers keep whole" do
      problems = Templates.corpus() |> Enum.flat_map(&TemplateExtras.problems/1)
      assert problems == [], Enum.join(problems, "\n")
    end

    test "the shells carry none – their events get the live passes" do
      for t <- Templates.corpus(), not TemplateExtras.wanted?(t) do
        refute Map.has_key?(t, TemplateExtras.ideas_key()), "#{t["slug"]} carries ideas"
        refute Map.has_key?(t, TemplateExtras.voice_key()), "#{t["slug"]} carries messages"
      end
    end

    test "the record carries ideas for its Memories page and no messages – nobody is counted down to it" do
      record = Templates.record_template()
      assert TemplateExtras.wanted?(record)
      refute TemplateExtras.voice_wanted?(record)
      assert %{"cards" => [_ | _]} = TemplateExtras.ideas(record)
      refute Map.has_key?(record, TemplateExtras.voice_key())
    end
  end

  describe "the keepers" do
    test "an idea that left the catalog, or a line that lost a fill-in, is a problem and is not carried" do
      t = %{
        "slug" => "x-test",
        "mimi_ideas" => %{"cards" => ["no_such_card"], "theme" => "", "media" => []},
        # The platform line fills in {title} and {how_soon}; this keeps neither.
        "mimi_voice" => %{"arc.d7" => "It's nearly here!"}
      }

      assert TemplateExtras.problems(t) == [
               ~s(x-test: idea "no_such_card" is not in the catalog),
               "x-test: message arc.d7 would be thrown away"
             ]

      assert TemplateExtras.ideas(t) == nil
      assert TemplateExtras.voice(t) == %{}
    end

    test "the requests are the passes' own, about the event a copy starts as" do
      t = Enum.find(Templates.corpus(), &(&1["slug"] == "potluck"))
      ideas = TemplateExtras.ideas_request(t)
      voice = TemplateExtras.voice_request(t)

      assert ideas.user =~ "Title: Potluck"
      assert ideas.system =~ "THE CATALOG"
      assert voice.user =~ "THE EVENT IS CALLED: Potluck"
      assert voice.user =~ "arc.d7"
      # A line the sender adds to says so, so it is written to be added to.
      assert voice.user =~ ~r/arc\.d1 – [^\n]*\n(  [^\n]*\n)*  sent with, straight after it: " at 7 PM · the place"/
    end
  end

  describe "a copy takes them with no model call" do
    setup do
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

      {:ok, owner} =
        Autogenesis.Accounts.register_user(%{
          email: "extras-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
        })

      {:ok, _, socket} =
        AutogenesisWeb.UserSocket
        |> socket("user_socket:#{owner.id}", %{user_id: owner.id})
        |> subscribe_and_join(AutogenesisWeb.UserChannel, "user:#{owner.id}", %{})

      %{socket: socket}
    end

    test "manual creation opens a private editable event without a template or model", %{socket: socket} do
      ref = push(socket, "create_blank_event", %{"title" => "  Game night  "})
      assert_reply ref, :ok, %{"build" => %{"id" => id}}, 5000
      build = Sandbox.get_build!(id)
      assert build.title == "Game night"
      assert build.visibility == "private"
      assert Jason.decode!(build.raw_code)["screens"]["home"]["type"] == "Page"

      session = Autogenesis.Accounts.create_api_session(Autogenesis.Accounts.get_user(build.owner_id))
      document = fn operation, args ->
        build_conn()
        |> Plug.Conn.put_req_header("authorization", "Bearer " <> session)
        |> post("/api/v1/page-documents/" <> operation, %{"arguments" => args})
        |> json_response(200)
      end

      draft = document.("create_draft", %{"event_id" => id, "idempotency_key" => "native-open"})
      read = document.("get_draft", %{"draft_id" => draft["draft_id"], "view" => "document"})
      updated = update_in(read["document"], ["screens", "home", "children"], fn nodes ->
        nodes ++ [%{"type" => "Text", "content" => "Doors at seven"}]
      end)
      edited = document.("edit_draft", %{
        "draft_id" => draft["draft_id"], "base_revision" => draft["revision"],
        "idempotency_key" => "native-edit", "operations" => [%{"op" => "replace_surface", "document" => updated}]
      })
      assert document.("validate_draft", %{"draft_id" => draft["draft_id"]})["valid"]
      refute Sandbox.get_build!(id).raw_code =~ "Doors at seven"
      result = document.("publish_draft", %{
        "draft_id" => draft["draft_id"], "base_revision" => edited["revision"],
        "idempotency_key" => "native-publish"
      })
      assert result["event_id"] == id
      assert Sandbox.get_build!(id).raw_code =~ "Doors at seven"
      assert List.last(Sandbox.list_app_versions_for_build(id)).prompt == "Page editor"

      ref = push(socket, "create_blank_event", %{"title" => "  "})
      assert_reply ref, :error, %{"message" => _}
    end

    test "Use this template: the copy has the template's ideas and its messages in the template's voice", %{socket: socket} do
      t = Enum.find(Templates.corpus(), &(TemplateExtras.wanted?(&1) and map_size(TemplateExtras.voice(&1)) > 0))
      assert t, "no gallery template carries messages"

      ref = push(socket, "clone_template_to_build", %{"slug" => t["slug"], "door" => "gallery"})
      assert_reply ref, :ok, %{"build" => %{"id" => id}}, 5000

      assert Sandbox.get_build!(id).ideas == TemplateExtras.ideas(t)
      assert Words.voiced_already?(id)

      # Stored exactly where the voice pass stores an event's lines.
      assert %{"voiced" => voiced} = Sandbox.Store.get_raw(id, "words", nil)
      assert voiced == TemplateExtras.voice(t)
    end

    test "Add past event: dated yesterday, over, one page to edit, and the record's ideas", %{socket: socket} do
      yesterday = Date.utc_today() |> Date.add(-1) |> Date.to_iso8601()

      ref = push(socket, "create_past_event", %{"time_shape" => %{"lifecycle" => "dated", "param" => yesterday}})
      assert_reply ref, :ok, %{"build" => %{"id" => id}}, 5000

      build = Sandbox.get_build!(id)
      assert build.retro
      assert build.lifecycle_param == yesterday
      assert build.ideas == TemplateExtras.ideas(Templates.record_template())
      refute Words.voiced_already?(id)

      # Over already, so it opens on its Memories page – and that is the only
      # page its host is offered.
      assert %{phase: "after", host_tabs: ["after"]} = Autogenesis.PagePhase.project(build)
    end
  end
end
