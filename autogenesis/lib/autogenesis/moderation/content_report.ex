defmodule Autogenesis.Moderation.ContentReport do
  @moduledoc "A user's report of a piece of user-generated content (an audio clip, a chat message, a direct message)."
  use Ecto.Schema
  import Ecto.Changeset

  schema "content_reports" do
    field(:build_id, :integer)
    field(:reporter_id, :integer)
    field(:kind, :string)
    field(:target_url, :string)
    field(:status, :string, default: "pending")

    # A reported MESSAGE (event chat or direct message). See the migration
    # 20260916210000 for what each carries and why there is no FK.
    field(:message_id, :integer)
    field(:reporter_token, :string)
    field(:reason, :string)
    field(:excerpt, :string)
    field(:reported_key, :string)
    # The hosts' decision, separate from the platform `status`.
    field(:host_status, :string)

    timestamps(type: :utc_datetime)
  end

  def changeset(report, attrs) do
    report
    |> cast(attrs, [
      :build_id,
      :reporter_id,
      :kind,
      :target_url,
      :status,
      :message_id,
      :reporter_token,
      :reason,
      :excerpt,
      :reported_key,
      :host_status
    ])
    |> validate_required([:kind, :target_url])
    |> validate_length(:target_url, max: 1000)
    |> validate_length(:kind, max: 40)
    |> unique_constraint([:kind, :message_id, :reporter_id], name: :content_reports_message_account_once)
    |> unique_constraint([:kind, :message_id, :reporter_token], name: :content_reports_message_guest_once)
  end
end
