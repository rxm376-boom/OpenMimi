defmodule Autogenesis.Workers.HeldPush do
  @moduledoc """
  UX-AUDIT-2 M1 — A PUSH DURING QUIET HOURS WAITS; IT IS NOT LOST.

  Quiet hours used to SKIP the push: somebody who set 10 PM – 7 AM and whose
  event's "is today" landed at 6:30 simply never heard it on their device. The
  in-app row still arrived, but the one message worth a buzz did not. Now the
  push is held until the window ends and sent then – checked again at that
  moment, because the person may have muted the category or moved their quiet
  hours in the meantime.

  One job per held push, `unique` on the collapse tag when it has one, so a
  lively chat overnight is one morning push rather than forty.
  """

  use Oban.Worker, queue: :default, max_attempts: 3

  require Logger

  alias Autogenesis.Notifications

  @doc "Hold `title`/`body` for `user_id` until their quiet hours end."
  def hold(user, title, body, opts) do
    at = Notifications.quiet_hours_end(user, DateTime.utc_now())

    args =
      %{
        "user_id" => user.id,
        "title" => title,
        "body" => body,
        "tag" => opts[:tag],
        "data" => opts[:data] || %{},
        "link" => opts[:link],
        "image" => opts[:image],
        "category" => opts[:category]
      }

    job_opts =
      case opts[:tag] do
        t when is_binary(t) and t != "" ->
          [scheduled_at: at, unique: [period: 86_400, keys: [:user_id, :tag], states: [:scheduled]], replace: [scheduled: [:args]]]

        _ ->
          [scheduled_at: at]
      end

    args |> new(job_opts) |> Oban.insert()

    Autogenesis.Funnel.track("push_held", %{user_id: user.id, props: %{"category" => to_string(opts[:category] || "")}})
    :ok
  rescue
    e ->
      Logger.warning("HeldPush.hold failed: #{Exception.message(e)}")
      :ok
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"user_id" => uid, "title" => title, "body" => body} = args}) do
    user = Autogenesis.Accounts.get_user!(uid)
    category = args["category"]

    cond do
      is_binary(category) and Autogenesis.Accounts.notification_channel_muted?(user, category, "push") ->
        :ok

      # Moved later since this was held: wait again rather than wake them.
      Notifications.quiet_hours_now?(user) ->
        hold(user, title, body, tag: args["tag"], data: args["data"], link: args["link"], image: args["image"], category: category)

      true ->
        Autogenesis.Push.notify(uid, title, body,
          tag: args["tag"],
          data: args["data"] || %{},
          link: args["link"],
          image: args["image"]
        )

        :ok
    end
  rescue
    _ -> :ok
  end
end
