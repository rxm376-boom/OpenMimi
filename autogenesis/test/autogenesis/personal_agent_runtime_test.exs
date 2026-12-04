defmodule Autogenesis.PersonalAgentRuntimeTest do
  use ExUnit.Case
  import Ecto.Query
  alias Autogenesis.Workers.PageAI
  alias Autogenesis.{AI, Accounts, ActionExecutor, LlmResult, Repo, Sandbox}

  test "Mimi answers a native request and runs a published event action with its own provider" do
    parent = self()

    Application.put_env(:autogenesis, :model_http_fixture, fn _url, opts ->
      payload = Keyword.fetch!(opts, :json)
      send(parent, {:platform_call, payload})
      {:ok, %{status: 200, body: %{"content" => [%{"type" => "text", "text" => ~s(["new"])}]}}}
    end)

    on_exit(fn -> Application.delete_env(:autogenesis, :model_http_fixture) end)

    assert {:ok, ~s(["new"])} =
             AI.assistant_chat("event", [%{role: "user", content: "Suggest a dish."}])

    assert_received {:platform_call, %{"messages" => [%{"role" => "user", "content" => "Suggest a dish."}]}}

    action = %{
      "type" => "llm_prompt",
      "target" => "tip",
      "append_to" => "menu",
      "format" => "json",
      "prompt_template" => "Add a dish."
    }

    {pending, [effect]} = ActionExecutor.execute(action, %{"menu" => ["first"]}, %{})
    assert pending["menu_pending"]
    task = LlmResult.fill_task(effect)
    assert merged = LlmResult.merge(pending, task.target, task.call.(), task.append)
    assert merged["menu"] == ["first", "new"]
    refute merged["menu_pending"]
    assert_received {:platform_call, %{"messages" => [%{"role" => "user", "content" => "Add a dish."}]}}

    {pending, [effect]} =
      ActionExecutor.execute(
        %{
          "type" => "ai_extract",
          "source" => "https://example.invalid/private-photo",
          "target" => "menu"
        },
        merged,
        %{}
      )

    assert pending["menu_pending"]
    task = LlmResult.fill_task(effect)
    result = task.call.()
    assert {:llm_error, _} = result

    assert %{"menu_pending" => false, "menu" => ["first", "new"]} =
             LlmResult.merge(pending, task.target, result, task.append)

    refute_received {:platform_call, _}
  end

  test "guest preview preserves the published answer without starting a page model job or web poll" do
    context = %{"page_preview" => true, "on_mount" => true}
    state = %{"answer" => "Last answer", "web" => [%{"closing" => "21:00"}]}
    sources = [%{"topic" => "web_extract", "target" => "web", "params" => %{}}]

    for action <- [
          %{"type" => "llm_prompt", "prompt_template" => "A tip", "target" => "answer"},
          %{"type" => "ai_extract", "source" => "receipt", "target" => "answer"},
          hd(sources) |> Map.put("type", "fetch_data"),
          %{"type" => "fetch_bundle", "sources" => sources}
        ] do
      assert {^state, []} = ActionExecutor.execute(action, state, context)
    end

    tree = %{"actions" => %{"read" => hd(sources) |> Map.put("type", "fetch_data")}}
    assert %{} == AutogenesisWeb.BuildChannel.Support.subscribe_live_topics(tree, "new")
  end

  test "a published action survives the client's exit and a worker restart without appending twice" do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    {:ok, user} = Accounts.register_user(%{email: "offline-#{Ecto.UUID.generate()}@example.org"})

    {:ok, build} =
      Sandbox.create_build(%{prompt: "Offline event", raw_code: "{}", owner_id: user.id})

    owner = self()

    Application.put_env(:autogenesis, :model_http_fixture, fn _url, _opts ->
      send(owner, :platform_call)
      {:ok, %{status: 200, body: %{"content" => [%{"type" => "text", "text" => ~s(["Done"])}]}}}
    end)

    on_exit(fn -> Application.delete_env(:autogenesis, :model_http_fixture) end)

    {client, ref} =
      spawn_monitor(fn ->
        assert {:ok, [:page_ai_queued]} =
                 Autogenesis.Builds.StateServer.update_on(build.id, "external", fn _ ->
                   state = %{"tip" => ["First"], "tip_pending" => true}
                   effects = [{:llm_prompt, "A tip", "tip", "json", true}]

                   LlmResult.stage(
                     build.id,
                     "external",
                     state,
                     effects,
                     fn _, signals -> signals end,
                     0
                   )
                 end)
      end)

    assert_receive {:DOWN, ^ref, :process, ^client, :normal}, 5000
    refute_received :platform_call
    worker = Oban.Worker.to_string(PageAI)

    job =
      Repo.one!(
        from j in Oban.Job,
          where:
            j.worker == ^worker and fragment("?->>'build_id' = ?", j.args, ^to_string(build.id))
      )

    now = DateTime.utc_now()

    Repo.update_all(from(j in Oban.Job, where: j.id == ^job.id),
      set: [state: "executing", attempted_at: DateTime.add(now, -16, :minute)]
    )

    PageAI.recover(now)
    assert Repo.get!(Oban.Job, job.id).state == "available"
    assert :ok = PageAI.perform(job)
    assert_receive :platform_call
    assert :ok = PageAI.perform(job)
    refute_received :platform_call

    assert %{"tip" => ["First", "Done"], "tip_pending" => false} =
             Sandbox.Store.get_raw(build.id, "app_state:external", %{})

    refute Map.has_key?(Repo.get!(Oban.Job, job.id).args, "effect")

    assert {:ok, [:page_ai_queued]} =
             Autogenesis.Builds.StateServer.update_on(build.id, "external", fn state ->
               effects = [{:llm_prompt, "Another", "tip", "json", true}]

               LlmResult.stage(
                 build.id,
                 "external",
                 Map.put(state, "tip_pending", true),
                 effects,
                 fn _, signals -> signals end
               )
             end)

    Repo.update_all(
      from(j in Oban.Job,
        where:
          j.worker == ^worker and j.id > ^job.id and
            fragment("?->>'build_id' = ?", j.args, ^to_string(build.id))
      ), set: [state: "discarded"])

    PageAI.recover(now)

    assert %{"tip" => ["First", "Done"], "tip_pending" => false, "tip_error" => message} =
             Sandbox.Store.get_raw(build.id, "app_state:external", %{})

    assert message =~ "Try again"
    refute_received :platform_call
  end

  test "a published website source extracts on change and reuses its readings between polls" do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    url = "https://venue.example.org/hours/#{Ecto.UUID.generate()}"
    params = %{"url" => url, "fields" => [%{"name" => "closing", "type" => "string"}]}

    Autogenesis.Warehouse.store("firecrawl_scrape", %{"url" => url}, %{
      "fetched_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "markdown" => "Closing time is 21:00.",
      "metadata" => ""
    })

    owner = self()

    Application.put_env(:autogenesis, :model_http_fixture, fn _url, opts ->
      payload = Keyword.fetch!(opts, :json)
      send(owner, {:extract, payload["max_tokens"]})

      {:ok,
       %{
         status: 200,
         body: %{
           "content" => [
             %{
               "type" => "tool_use",
               "name" => "emit_records",
               "input" => %{"records" => [%{"closing" => "21:00"}]}
             }
           ]
         }
       }}
    end)

    on_exit(fn -> Application.delete_env(:autogenesis, :model_http_fixture) end)

    assert {:ok, [%{"closing" => "21:00"}] = rows} =
             Autogenesis.Providers.WebExtract.fetch(params)

    assert_receive {:extract, 8192}
    assert {:ok, ^rows} = Autogenesis.Providers.WebExtract.fetch(params)
    refute_received {:extract, _}
  end
end
