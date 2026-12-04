defmodule Autogenesis.Notifications.Rehydrator do
  @moduledoc """
  Boot-time recovery for notification rules on TopicServer-managed topics.

  RuleEvaluator processes are spawned when a rule is CREATED and live only in
  memory. The sweeper deliberately skips managed topics (they're push-based).
  So without this module, a server restart orphans every managed-topic rule:
  the row sits in the DB, no evaluator is subscribed, and the user's alerts
  silently never fire again — the worst possible failure mode for the
  product's flagship feature.

  On boot (after the registries/supervisors are up), this loads the distinct
  {topic, params} series of all managed-topic rules and ensures a
  RuleEvaluator for each. Idempotent; failures are logged per-series and
  never crash the app.
  """

  use GenServer
  require Logger
  import Ecto.Query

  alias Autogenesis.Repo
  alias Autogenesis.Notifications.Rule
  alias Autogenesis.Topics.RuleEvaluator

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl GenServer
  def init(_opts) do
    # Rehydrate in handle_continue so supervisor startup isn't blocked on
    # DB reads or evaluator spawns.
    {:ok, %{}, {:continue, :rehydrate}}
  end

  @impl GenServer
  def handle_continue(:rehydrate, state) do
    managed = Autogenesis.Providers.managed_topic_list()

    series =
      from(r in Rule,
        where: r.topic in ^managed and r.enabled == true,
        select: {r.topic, r.params},
        distinct: true
      )
      |> Repo.all()

    started =
      Enum.count(series, fn {topic, params} ->
        case RuleEvaluator.ensure_started(topic, params || %{}) do
          {:ok, _pid} ->
            true

          {:error, {:already_started, _pid}} ->
            true

          {:error, reason} ->
            Logger.warning(
              "Notifications.Rehydrator: evaluator failed for topic=#{topic} " <>
                "params=#{inspect(params)}: #{inspect(reason)}"
            )

            false
        end
      end)

    Logger.info(
      "Notifications.Rehydrator: #{started}/#{length(series)} rule-evaluator series ensured"
    )

    {:noreply, state}
  end
end
