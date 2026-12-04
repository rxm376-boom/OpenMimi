defmodule Autogenesis.UrlGuard do
  @moduledoc """
  Shared SSRF guard for every path that fetches a URL an app author (or the
  build LLM) chose: Feed autodiscovery/polls, ScraperProxy (web_scrape /
  web_extract via Firecrawl), and any future arbitrary-URL provider.

  History: this logic lived private inside `Providers.Feed`, which meant the
  OTHER arbitrary-URL path (ScraperProxy) shipped with no validation at all —
  any AST-authored URL (file://, localhost, private ranges) was forwarded to
  the scrape vendor on our credential. One guard, every caller.

  Scope honesty (same as the original): http(s) only, standard ports, no
  credentials, no loopback/private/link-local IP literals or obvious internal
  hostnames. DNS-rebinding-grade protection would need a resolving proxy;
  this blocks the practical cases.
  """

  @doc """
  `{:ok, url}` when the URL is safe to fetch, `{:error, :unsafe}` otherwise.
  """
  @spec check(String.t()) :: {:ok, String.t()} | {:error, :unsafe}
  def check(url) when is_binary(url) do
    uri = URI.parse(url)

    cond do
      uri.scheme not in ["http", "https"] -> {:error, :unsafe}
      uri.userinfo != nil -> {:error, :unsafe}
      uri.port not in [80, 443] -> {:error, :unsafe}
      not is_binary(uri.host) or uri.host == "" -> {:error, :unsafe}
      unsafe_host?(String.downcase(uri.host)) -> {:error, :unsafe}
      true -> {:ok, url}
    end
  end

  def check(_), do: {:error, :unsafe}

  @doc "Boolean form for `if` sites."
  @spec safe?(String.t()) :: boolean()
  def safe?(url) do
    match?({:ok, _}, check(url))
  end

  defp unsafe_host?(host) do
    host in ["localhost", "0.0.0.0", "metadata.google.internal"] or
      String.ends_with?(host, [".local", ".internal", ".localhost"]) or
      private_ip_literal?(host)
  end

  defp private_ip_literal?(host) do
    case :inet.parse_address(String.to_charlist(host)) do
      {:ok, {10, _, _, _}} -> true
      {:ok, {127, _, _, _}} -> true
      {:ok, {169, 254, _, _}} -> true
      {:ok, {172, b, _, _}} when b >= 16 and b <= 31 -> true
      {:ok, {192, 168, _, _}} -> true
      {:ok, {0, _, _, _}} -> true
      {:ok, ip} when tuple_size(ip) == 8 -> ipv6_private?(ip)
      _ -> false
    end
  end

  defp ipv6_private?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  defp ipv6_private?({h, _, _, _, _, _, _, _}) when h >= 0xFC00 and h <= 0xFDFF, do: true
  defp ipv6_private?({0xFE80, _, _, _, _, _, _, _}), do: true
  defp ipv6_private?(_), do: false
end
