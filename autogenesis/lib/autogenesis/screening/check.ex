defmodule Autogenesis.Screening.Check do
  @moduledoc """
  One verdict of Mimi's on one thing a guest added, and what became of it.
  See `Autogenesis.Screening` and the `create_screenings` migration.
  """
  use Ecto.Schema
  import Ecto.Changeset

  # `item` (UX-AUDIT-6 M2): a reported photo, guestbook entry or review –
  # the ref is `Moderation.item_target/1`.
  @subjects ~w(photo message report entry upload item)
  # `pending`: a page upload held the moment it landed, its verdict to come.
  @verdicts ~w(ok flag error pending)
  @outcomes ~w(shown hidden held released removed kept)

  def subjects, do: @subjects
  def outcomes, do: @outcomes

  schema "screenings" do
    field :build_id, :integer
    field :subject, :string
    field :ref, :string
    field :author_key, :string
    field :author_name, :string
    field :excerpt, :string
    field :verdict, :string
    field :category, :string
    field :description, :string
    field :mode, :string
    field :outcome, :string
    field :decided_by, :string
    field :decided_at, :utc_datetime
    field :payload, :map
    field :input_tokens, :integer, default: 0
    field :output_tokens, :integer, default: 0
    field :cost_micro_usd, :integer, default: 0

    timestamps(type: :utc_datetime)
  end

  def changeset(check, attrs) do
    check
    |> cast(attrs, [
      :build_id, :subject, :ref, :author_key, :author_name, :excerpt, :verdict, :category,
      :description, :mode, :outcome, :decided_by, :decided_at, :payload, :input_tokens,
      :output_tokens, :cost_micro_usd
    ])
    |> validate_required([:build_id, :subject, :ref, :verdict])
    |> validate_inclusion(:subject, @subjects)
    |> validate_inclusion(:verdict, @verdicts)
    |> validate_inclusion(:outcome, @outcomes)
    |> validate_length(:author_name, max: 80)
  end
end
