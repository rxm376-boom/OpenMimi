defmodule Autogenesis.Workers.GlobalNotificationWorker do
  @moduledoc """
  Delivers buildless one-off reminders created from the global Notifications
  screen. Every fire lands in automation_events.
  """

  use Oban.Worker, queue: :default

  alias Autogenesis.Notifications

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"user_id" => user_id, "message" => message} = args})
      when is_integer(user_id) and is_binary(message) do
    channels =
      case args["channels"] do
        list when is_list(list) ->
          Enum.uniq(["in_app" | Enum.filter(list, &(&1 in ["email", "push"]))])

        _ ->
          ["in_app"]
      end

    # Still a row, so one-off volume is queryable.
    Autogenesis.AutomationLog.record("one_off_fire", %{user_id: user_id})

    Notifications.deliver(
      %{id: nil, user_id: user_id, build_id: nil, channels: channels},
      %{
        rule_id: nil,
        origin: :mine,
        user_id: user_id,
        build_id: nil,
        topic: "reminder",
        message: message,
        # Carry the delay + channels so a fired reminder in History can be
        # re-armed ("refresh") with the same timing and delivery.
        data: %{
          "source" => args["source"] || "custom_notification",
          "delay_minutes" => args["delay_minutes"],
          "channels" => channels
        }
      }
    )

    :ok
  end

  def perform(_job), do: :ok
end
