defmodule Autogenesis.NotificationRequest do
  @moduledoc """
  One row per natural-language notification/automation CREATION attempt — the
  notification-side analogue of GenerationCost + BuildFailure. Captures the
  prompt, what we resolved it to (`kind`), the `outcome` (created / existing /
  error), the `error_reason`, and the token usage + derived cost of the
  translation/classification calls.

  Token usage is accumulated through the per-process dictionary (the same idea
  the Claude build path uses): the channel handler calls `reset_usage/0` before
  it routes the request, each Gemini call site calls `add_usage/1` on a 200
  body, and the handler reads `take_usage/0` when it records the row. This keeps
  the translate/classify function signatures untouched.

  Best-effort: `record/1` never raises into the caller.

      -- failure rate + reasons
      SELECT outcome, count(*) FROM notification_requests GROUP BY 1;
      SELECT error_reason, count(*) FROM notification_requests
      WHERE outcome = 'error' GROUP BY 1 ORDER BY 2 DESC;

      -- spend
      SELECT date_trunc('day', inserted_at), sum(cost_micro_usd)
      FROM notification_requests GROUP BY 1;
  """

  use Ecto.Schema
  import Ecto.Changeset
  require Logger

  # The platform model's rates (AI-DOOR-PLAN), in MICRO-USD per token (i.e.
  # USD/1M) – read from Provider.platform_pricing/0, the one price list, so a
  # model change cannot leave this table on the old one (it said Haiku's $1/$5
  # for months after the translators moved to Sonnet). Stored cost is computed
  # at write time, so historical rows keep the value they were billed at.

  @primary_key {:id, :id, autogenerate: true}

  schema "notification_requests" do
    field :user_id, :integer
    field :build_id, :integer
    field :surface, :string
    field :prompt, :string
    field :kind, :string
    field :outcome, :string
    field :error_reason, :string
    field :input_tokens, :integer, default: 0
    field :output_tokens, :integer, default: 0
    field :cost_micro_usd, :integer, default: 0
    field :inserted_at, :utc_datetime_usec
  end

  @fields ~w(user_id build_id surface prompt kind outcome error_reason
             input_tokens output_tokens cost_micro_usd inserted_at)a

  def changeset(row, attrs) do
    row
    |> cast(attrs, @fields)
    |> validate_required([:surface, :outcome, :inserted_at])
    # prompts/reasons can be long; keep columns tidy.
    |> update_change(:prompt, &trim/1)
    |> update_change(:error_reason, &trim/1)
  end

  defp trim(nil), do: nil
  defp trim(s) when is_binary(s), do: String.slice(s, 0, 4000)
  defp trim(other), do: other

  @doc "Insert a request row. Returns :ok regardless (best-effort)."
  def record(attrs) when is_map(attrs) do
    {input, output} = take_usage()

    attrs =
      attrs
      |> Map.put_new(:inserted_at, DateTime.utc_now())
      |> Map.put_new(:input_tokens, input)
      |> Map.put_new(:output_tokens, output)
      |> Map.put_new(:cost_micro_usd, cost_micro_usd(input, output))

    %__MODULE__{}
    |> changeset(attrs)
    |> Autogenesis.Repo.insert()
    |> case do
      {:ok, _} -> :ok
      {:error, cs} -> Logger.warning("notification_request insert failed: #{inspect(cs)}")
    end

    :ok
  rescue
    e ->
      Logger.warning("notification_request record raised: #{inspect(e)}")
      :ok
  end

  @doc "Derive integer micro-USD cost from token counts (approximate, see rates)."
  def cost_micro_usd(input, output) when is_integer(input) and is_integer(output) do
    p = Autogenesis.AI.Provider.platform_pricing()
    round(input * p.input + output * p.output)
  end

  def cost_micro_usd(_, _), do: 0

  # ---- per-process token accumulation -------------------------------------

  @doc "Start a fresh usage accumulator for this request (call before routing)."
  def reset_usage, do: Process.put(:notif_usage, {0, 0})

  @doc """
  Accumulate token usage from a Gemini (OpenAI-compatible) 200 response body.
  Tolerant of string/atom keys and a missing usage block.
  """
  def add_usage(body) do
    usage = get_any(body, "usage") || %{}
    prompt = to_int(get_any(usage, "prompt_tokens"))
    completion = to_int(get_any(usage, "completion_tokens"))
    {i, o} = Process.get(:notif_usage, {0, 0})
    Process.put(:notif_usage, {i + prompt, o + completion})
    body
  rescue
    _ -> body
  end

  @doc "Accumulate explicit token counts (e.g. from an Anthropic usage block)."
  def add_usage_tokens(input, output) do
    {i, o} = Process.get(:notif_usage, {0, 0})
    Process.put(:notif_usage, {i + to_int(input), o + to_int(output)})
    :ok
  end

  @doc "Read and clear the accumulated {input_tokens, output_tokens}."
  def take_usage do
    usage = Process.get(:notif_usage, {0, 0})
    Process.delete(:notif_usage)
    usage
  end

  defp get_any(map, key) when is_map(map),
    do: Map.get(map, key) || Map.get(map, safe_atom(key))

  defp get_any(_, _), do: nil

  defp safe_atom(k) do
    String.to_existing_atom(k)
  rescue
    _ -> :__missing__
  end

  defp to_int(n) when is_integer(n), do: n
  defp to_int(n) when is_float(n), do: round(n)
  defp to_int(_), do: 0
end
