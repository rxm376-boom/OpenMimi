defmodule Autogenesis.AgentDrafts.PublishWorker do
  @moduledoc "Refresh event indexes and connected clients after a committed agent publish."
  use Oban.Worker, queue: :builds, max_attempts: 5
  alias Autogenesis.{Builds, Notifications, Sandbox}

  @impl true
  def perform(%Oban.Job{args: %{"build_id" => id} = args}) do
    if build = Sandbox.get_build(id) do
      # Always use the latest saved version, including on a retry.
      if args["refresh_details"], do: Sandbox.refresh_event_details(build)
      Builds.sync_schedules(id, build.raw_code)
      Notifications.revalidate_rules_for_build(id)
      Autogenesis.ShareArt.warm_later(id)
      versions = Sandbox.list_app_versions_for_build(id)

      result = %{
        ast: Jason.decode!(build.raw_code),
        build: build,
        saved: true,
        versions: versions,
        latest_index: max(0, length(versions) - 1)
      }

      Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{id}", {:build_evolved, result})

      for user_id <- Sandbox.audience_user_ids(id) do
        Phoenix.PubSub.broadcast(
          Autogenesis.PubSub,
          "user_builds_#{user_id}",
          {:rail_changed, build}
        )
      end
    end

    :ok
  end
end
