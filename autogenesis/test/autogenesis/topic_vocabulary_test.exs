defmodule Autogenesis.TopicVocabularyTest do
  # LIVE-DATA-PLAN §7 — the live-data vocabulary was kept in three hand-typed
  # places (the build model's list, intake's prose, the validator's allowlist)
  # and they had drifted. One list now; these pin that it stays one.
  use ExUnit.Case, async: true

  alias Autogenesis.{AI, Intake, Templates, TopicValidator}

  test "intake is told about every topic the build model can be sent" do
    for mode <- [:generate, :evolve] do
      prompt = Intake.__system_prompt__(mode)

      missing = Enum.reject(AI.available_topics(), &(prompt =~ ~r/^#{&1}\s{2,}/m))
      assert missing == [], "intake (#{mode}) never names #{inspect(missing)}"
    end
  end

  test "the validator accepts exactly the taught topics plus the retired ones" do
    assert Enum.sort(TopicValidator.allowed_topics()) ==
             Enum.sort(AI.available_topics() ++ TopicValidator.retired_topics())

    assert TopicValidator.retired_topics() -- AI.available_topics() == TopicValidator.retired_topics(),
           "a retired topic is still being taught"
  end

  test "every topic a routable exemplar fetches is one intake can choose" do
    fetched =
      for slug <- Templates.routable_slugs(),
          ast = (Templates.get_by_slug(slug) || %{})["ast"] || %{},
          action <- Map.values(ast["actions"] || %{}),
          topic <- topics_in(action),
          uniq: true,
          do: topic

    assert fetched -- AI.available_topics() == []
  end

  test "the markets schema admits the crypto the provider serves" do
    assert AI.__prompt_topics__(["markets"]) =~ "crypto"
  end

  defp topics_in(%{"type" => "fetch_data", "topic" => t}) when is_binary(t), do: [t]
  defp topics_in(%{"type" => "fetch_bundle", "sources" => s}) when is_list(s), do: for(%{"topic" => t} <- s, do: t)
  defp topics_in(%{"type" => "sequence", "steps" => s}) when is_list(s), do: Enum.flat_map(s, &topics_in/1)
  defp topics_in(_), do: []
end
