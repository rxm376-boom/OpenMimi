defmodule Autogenesis.HostCheck do
  @moduledoc """
  THE HOST AS SENSOR — a desk row that is a QUESTION, for the things the
  platform cannot see.

  Her rule: the manager must not chase a guest about something the host
  already knows. "Have you paid for bowling?" is the wrong first move; "did
  John pay you?" is the right one, and only the answer to that unlocks a word
  to John.

  THE LINE THIS DRAWS, and it is the same one `Checkback` rests on: the
  manager acts on facts the platform COUNTS — who has answered, what is
  unclaimed, who owes an ask, who is waiting at the door. Everything else it
  does not know, and until now the honest thing was to say nothing at all.
  This is the other way to be honest about it: ask the one person who does
  know, once, and record what they said.

  WHY IT IS NOT AUTOMATABLE, ever. A check is a question to a person. "Let
  Mimi act" hands over acts, and no switch can answer a question on somebody's
  behalf — so the family is deliberately absent from `Manager.@act_families`,
  and the act a "no" unlocks is a proposal the host still taps.

  THE FIRST CHECK, and the reason this is not a gate with nothing behind it:
  `PayButton` carries `link amount note label currency` and NO write path
  (component_reference.ex) — the page collects money through somebody else's
  payment link, so the platform can see that money is owed and can never see
  who paid. `Settlement` is the opposite and is deliberately not covered: it
  declares a `settle_action`, so transfers ARE recorded and asking would be
  asking about something already on the page.

  Storage is a platform-owned Store row, per event, never in the AST — the
  answer is a fact about the world, not about the page.
  """

  alias Autogenesis.Sandbox

  @store_key "host_checks"

  # Closed, like every other vocabulary here. A check is added by teaching the
  # table, the watcher that raises it, and the words — never by a caller
  # inventing a key.
  #
  # `one_day` (DAYS-AND-SLOTS-PLAN §A4): a trip with no last day – "is it
  # really one day?" A day trip is real, so this asks rather than assumes, and
  # "yes" is the end of it.
  @checks ~w(settle one_day)

  # yes = the thing is done, no = it is not, never = stop asking about it.
  # Three, because "stop asking" is a real answer and a host who is told a
  # question is not going away stops trusting the desk.
  @answers ~w(yes no never)

  def checks, do: @checks
  def answers, do: @answers
  def valid?(check), do: check in @checks

  @doc "What the host has said about this check, or nil if they have not been asked."
  def answer(build_id, check)

  def answer(build_id, check) when is_integer(build_id) and is_binary(check) do
    with true <- check in @checks,
         %{} = stored <- Sandbox.Store.get_raw(build_id, @store_key, nil),
         %{"answer" => a} <- Map.get(stored, check),
         true <- a in @answers do
      a
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def answer(_build_id, _check), do: nil

  @doc """
  Record what the host said. Returns {:ok, answer} | {:error, :invalid}.

  An unknown check or answer is refused rather than stored: this row decides
  whether a message goes to somebody, so a value nobody has taught must not
  be able to reach it.
  """
  def record(build_id, check, answer)

  def record(build_id, check, answer)
      when is_integer(build_id) and check in @checks and answer in @answers do
    stored =
      case Sandbox.Store.get_raw(build_id, @store_key, nil) do
        %{} = m -> m
        _ -> %{}
      end

    at = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

    Sandbox.Store.put_quiet(
      build_id,
      @store_key,
      Map.put(stored, check, %{"answer" => answer, "at" => at})
    )

    {:ok, answer}
  rescue
    _ -> {:error, :failed}
  end

  def record(_build_id, _check, _answer), do: {:error, :invalid}

  @doc "The options a check offers, as the desk renders them."
  def options("settle") do
    [
      %{"value" => "yes", "label" => "Everyone has"},
      %{"value" => "no", "label" => "Not everyone"},
      %{"value" => "never", "label" => "Don't ask"}
    ]
  end

  def options("one_day") do
    [
      %{"value" => "yes", "label" => "Yes, one day"},
      %{"value" => "no", "label" => "No, it runs longer"}
    ]
  end

  def options(_), do: []
end
