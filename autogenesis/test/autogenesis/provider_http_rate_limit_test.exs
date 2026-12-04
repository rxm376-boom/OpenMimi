defmodule Autogenesis.ProviderHTTPRateLimitTest do
  @moduledoc """
  A 429 IS "NOT NOW" FOR EVERY CALLER, AND NOBODY WAITS IN LINE FOR IT.

  Walk, Journey 34 (Oct 3 2026): opening a past trip waited 14 s on a
  rate-limited weather day – Req's `:transient` retry slept through the
  vendor's backoff inside the join, and the app gave up with a raw exception.
  Now a 429 is never retried inline: it pauses the vendor's bucket (for its
  Retry-After, or a short default when it gives none) and the next call
  answers `:rate_limited` at once without reaching the vendor. A 5xx is still
  retried once, as before.
  """
  use ExUnit.Case, async: false

  alias Autogenesis.ProviderHTTP
  alias Autogenesis.Topics.RateLimiter

  # A keyless, user-driven vendor no other test calls; its bucket is dropped
  # after each test so the next starts full.
  @vendor :dictionary_api

  setup do
    RateLimiter.ensure_tables()
    :ets.delete(:topics_rate_limiter, @vendor)
    on_exit(fn -> :ets.delete(:topics_rate_limiter, @vendor) end)
    {:ok, calls} = Agent.start_link(fn -> 0 end)
    %{calls: calls}
  end

  defp answering(calls, status) do
    fn conn ->
      Agent.update(calls, &(&1 + 1))
      Plug.Conn.send_resp(conn, status, "")
    end
  end

  test "a 429 is asked once, and the next call does not reach the vendor", %{calls: calls} do
    assert {:ok, %{status: 429}} =
             ProviderHTTP.get(@vendor, "https://vendor.test/a", plug: answering(calls, 429), retry_delay: 0)

    assert Agent.get(calls, & &1) == 1
    assert RateLimiter.bucket_state(@vendor).tokens == 0

    assert {:error, :rate_limited} =
             ProviderHTTP.get(@vendor, "https://vendor.test/b", plug: answering(calls, 429), retry_delay: 0)

    assert Agent.get(calls, & &1) == 1
  end

  test "a 503 is still asked again once", %{calls: calls} do
    assert {:ok, %{status: 503}} =
             ProviderHTTP.get(@vendor, "https://vendor.test/c", plug: answering(calls, 503), retry_delay: 0)

    assert Agent.get(calls, & &1) == 2
  end
end
