defmodule Autogenesis.Sandbox.CheckIn do
  @moduledoc """
  One arrival at an event (see `Autogenesis.CheckIns`). `member_key` is the
  unified member id, or nil for a walk-in, who carries `name` instead.
  """
  use Ecto.Schema
  import Ecto.Changeset

  # `join` – a tap on the personal call link (CALLS-PLAN §2); `zoom` – a join
  # Zoom reported for somebody who never tapped it (§3.4).
  @methods ~w(scan code list walk_in join zoom)
  @party_max 11

  schema "check_ins" do
    belongs_to :build, Autogenesis.Sandbox.Build
    field :member_key, :string
    field :name, :string
    field :party, :integer, default: 1
    field :method, :string
    field :checked_in_by, :string
    # DAYS-AND-SLOTS-PLAN §A1: which day's door – 0 for the whole event (every
    # one-day event, and every day the host does not count on its own), N for
    # day N of a several-day event whose host counts that day.
    field :day, :integer, default: 0

    timestamps(type: :utc_datetime)
  end

  def party_max, do: @party_max

  def changeset(check_in, attrs) do
    check_in
    |> cast(attrs, [:build_id, :member_key, :name, :party, :method, :checked_in_by, :day])
    |> validate_required([:build_id, :method])
    |> validate_inclusion(:method, @methods)
    |> validate_number(:party, greater_than_or_equal_to: 1, less_than_or_equal_to: @party_max)
    |> validate_length(:name, max: 80)
    |> validate_number(:day, greater_than_or_equal_to: 0, less_than_or_equal_to: Autogenesis.Sandbox.Build.max_span_days())
    |> validate_identity()
    |> unique_constraint([:build_id, :member_key, :day], name: :check_ins_build_id_member_key_day_index)
  end

  # Somebody on the list, or a walk-in with a name — never neither.
  defp validate_identity(changeset) do
    key = get_field(changeset, :member_key)
    name = get_field(changeset, :name)

    if (is_binary(key) and key != "") or (is_binary(name) and String.trim(name) != "") do
      changeset
    else
      add_error(changeset, :name, "can't be blank")
    end
  end
end
