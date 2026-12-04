defmodule Autogenesis.TopicParams do
  @moduledoc """
  THE param canonicalizer for topic subscriptions.

  Before this module the same structural canonicalization existed in SIX
  places — `Topics.Registry.canonical/1`, `Topics.Server.canonicalize/1`,
  `Topics.PushServer` (its own copy), `Topics.RuleEvaluator.normalize/1`,
  `Workers.NotificationSweeper` (hash-side), and `DataSnapshots` — any one
  of which could drift and split "one logical subscription" into two server
  processes, two dedup identities, or two snapshot series. One module, one
  answer.

  Two layers, deliberately separate:

    * `canonical/1` — STRUCTURAL: stable ordering for maps, structure
      preserved exactly (the old `to_string/1` collapse crashed on nested
      values and collided list params). Safe for any term.

    * `content_hash/1` — the change-detection hash over a canonicalized
      term, honoring the `%{"content_hash" => h}` self-hashing convention
      (a provider that already computed a content hash IS its own change
      signal — hashing the wrapper map around it would also hash timestamps
      and refire on every poll). v1's Topics.Server was missing that
      special case while the sweeper and evaluator had it.

  Topic-SEMANTIC normalization (rounding coords, canonical symbols) stays in
  `DataResolver.topic_key_params/2` — it needs per-topic knowledge. This
  module is the layer below it.
  """

  @doc "Stable structural canonical form. Maps become sorted key-value lists."
  def canonical(m) when is_map(m) do
    m
    |> Enum.map(fn {k, v} -> {to_string(k), canonical(v)} end)
    |> Enum.sort()
  end

  def canonical(l) when is_list(l), do: Enum.map(l, &canonical/1)
  def canonical(v) when is_binary(v) or is_number(v) or is_boolean(v) or is_nil(v), do: v
  def canonical(other), do: inspect(other)

  @doc """
  Change-detection hash. A value carrying its own `"content_hash"` is hashed
  by that hash alone (the self-hashing convention: web_scrape et al).
  """
  def content_hash(%{"content_hash" => h}) when is_binary(h) and h != "" do
    :crypto.hash(:sha256, h) |> Base.encode16(case: :lower)
  end

  def content_hash(value) do
    value
    |> canonical()
    |> :erlang.term_to_binary()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end
end
