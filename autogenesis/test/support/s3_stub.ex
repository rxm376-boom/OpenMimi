defmodule Autogenesis.S3Stub do
  @moduledoc """
  An in-memory S3 behind ExAws's own HTTP-client seam
  (`config :ex_aws, http_client:`), so every call under test runs the REAL
  ExAws pipeline — operation building, URL encoding, SigV4 signing, error
  mapping — and only the wire is replaced.

  AT LEAST AS STRICT AS S3 where the code under test depends on it:

    * an unsigned request (no `authorization` header) is a 403;
    * HEAD answers only headers: `content-length` and the STORED
      `content-type`, 404 for a missing key;
    * GET honours `range: bytes=a-b` with a 206 and a
      `content-range: bytes a-b/total`, clamps b to the end, and answers 416
      for a range starting at or past the end (an empty object included);
      without a Range it is a 200 with the whole body;
    * PUT stores the body with the request's content-type;
    * DELETE is a 204 whether or not the key existed (S3 does the same);
    * ListObjectsV2 (`GET /bucket/?list-type=2&prefix=`) lists stored keys
      under the prefix in one untruncated page, and a multi-object delete
      (`POST /bucket/?delete`) removes every `<Key>` it names.

  Every request is logged as `{method, key, range | nil}` for assertions such
  as "a HEAD refused it and nothing was downloaded".

  `test_helper.exs` installs it for the whole suite, so no test reaches the
  real bucket. A test that asserts on storage installs it again to start
  empty (it must be `async: false`, the client is global):

      setup do
        Autogenesis.S3Stub.install()
        on_exit(&Autogenesis.S3Stub.uninstall/0)
      end
  """

  @behaviour ExAws.Request.HttpClient

  @objects :autogenesis_s3_stub_objects
  @log :autogenesis_s3_stub_log

  def install do
    for t <- [@objects, @log] do
      if :ets.whereis(t) == :undefined do
        :ets.new(t, [:named_table, :public, if(t == @log, do: :ordered_set, else: :set)])
      else
        :ets.delete_all_objects(t)
      end
    end

    previous = Map.new([:http_client, :access_key_id, :secret_access_key], &{&1, Application.get_env(:ex_aws, &1)})
    :persistent_term.put({__MODULE__, :previous}, previous)

    Application.put_env(:ex_aws, :http_client, __MODULE__)
    Application.put_env(:ex_aws, :access_key_id, "AKIDSTUBSTUBSTUB")
    Application.put_env(:ex_aws, :secret_access_key, "stub-secret-stub-secret")
    :ok
  end

  def uninstall do
    previous = :persistent_term.get({__MODULE__, :previous}, %{})

    for {k, v} <- previous do
      if is_nil(v), do: Application.delete_env(:ex_aws, k), else: Application.put_env(:ex_aws, k, v)
    end

    :ok
  end

  def put(key, bytes, content_type \\ "image/jpeg"), do: :ets.insert(@objects, {key, bytes, content_type})

  def exists?(key), do: :ets.lookup(@objects, key) != []

  def log, do: :ets.tab2list(@log) |> Enum.map(fn {_, entry} -> entry end)

  def clear_log, do: :ets.delete_all_objects(@log)

  @impl true
  def request(method, url, body \\ "", headers \\ [], _http_opts \\ []) do
    key = key_from(url)
    range = header(headers, "range")
    :ets.insert(@log, {System.unique_integer([:monotonic]), {method, key, range}})

    cond do
      header(headers, "authorization") == nil ->
        {:ok, %{status_code: 403, headers: [], body: "<Error><Code>AccessDenied</Code></Error>"}}

      key == "" and method == :get and Map.has_key?(query(url), "list-type") ->
        list(query(url))

      key == "" and method == :post and Map.has_key?(query(url), "delete") ->
        delete_many(IO.iodata_to_binary(body || ""))

      true ->
        respond(method, key, body, headers, range)
    end
  end

  defp query(url), do: URI.decode_query(URI.parse(url).query || "")

  # ListObjectsV2, one page, keys in S3's (byte) order under `prefix`.
  defp list(q) do
    prefix = Map.get(q, "prefix", "")

    contents =
      :ets.tab2list(@objects)
      |> Enum.map(&elem(&1, 0))
      |> Enum.filter(&String.starts_with?(&1, prefix))
      |> Enum.sort()
      |> Enum.map(fn k -> "<Contents><Key>#{xml_escape(k)}</Key><Size>1</Size></Contents>" end)

    body =
      ~s(<?xml version="1.0" encoding="UTF-8"?><ListBucketResult><Name>test-uploads</Name><Prefix>#{xml_escape(prefix)}</Prefix>) <>
        "<KeyCount>#{length(contents)}</KeyCount><IsTruncated>false</IsTruncated>#{Enum.join(contents)}</ListBucketResult>"

    {:ok, %{status_code: 200, headers: [], body: body}}
  end

  # Multi-object delete: every named key goes, and S3 answers 200 with a
  # DeleteResult (a key that did not exist is still "Deleted").
  defp delete_many(xml) do
    keys =
      ~r"<Key>(.*?)</Key>"s
      |> Regex.scan(xml, capture: :all_but_first)
      |> Enum.map(fn [k] -> xml_unescape(k) end)

    Enum.each(keys, &:ets.delete(@objects, &1))

    deleted = Enum.map_join(keys, fn k -> "<Deleted><Key>#{xml_escape(k)}</Key></Deleted>" end)
    {:ok, %{status_code: 200, headers: [], body: ~s(<?xml version="1.0" encoding="UTF-8"?><DeleteResult>#{deleted}</DeleteResult>)}}
  end

  defp xml_escape(s), do: s |> String.replace("&", "&amp;") |> String.replace("<", "&lt;") |> String.replace(">", "&gt;")

  defp xml_unescape(s),
    do: s |> String.replace("&lt;", "<") |> String.replace("&gt;", ">") |> String.replace("&quot;", "\"") |> String.replace("&apos;", "'") |> String.replace("&amp;", "&")

  defp respond(:put, key, body, headers, _range) do
    put(key, IO.iodata_to_binary(body || ""), header(headers, "content-type") || "binary/octet-stream")
    {:ok, %{status_code: 200, headers: [], body: ""}}
  end

  defp respond(:delete, key, _body, _headers, _range) do
    :ets.delete(@objects, key)
    {:ok, %{status_code: 204, headers: [], body: ""}}
  end

  defp respond(method, key, _body, _headers, range) when method in [:head, :get] do
    case :ets.lookup(@objects, key) do
      [] ->
        {:ok, %{status_code: 404, headers: [], body: if(method == :get, do: "<Error><Code>NoSuchKey</Code></Error>", else: "")}}

      [{^key, bytes, type}] when method == :head ->
        {:ok, %{status_code: 200, headers: [{"content-length", Integer.to_string(byte_size(bytes))}, {"content-type", type}], body: ""}}

      [{^key, bytes, type}] ->
        get(bytes, type, range)
    end
  end

  defp get(bytes, type, nil) do
    {:ok, %{status_code: 200, headers: [{"content-length", Integer.to_string(byte_size(bytes))}, {"content-type", type}], body: bytes}}
  end

  defp get(bytes, type, range) do
    size = byte_size(bytes)
    [_, a, b] = Regex.run(~r/^bytes=(\d+)-(\d+)$/, range)
    {a, b} = {String.to_integer(a), String.to_integer(b)}

    if a >= size do
      {:ok, %{status_code: 416, headers: [], body: "<Error><Code>InvalidRange</Code></Error>"}}
    else
      b = min(b, size - 1)
      part = binary_part(bytes, a, b - a + 1)

      {:ok,
       %{
         status_code: 206,
         headers: [
           {"content-length", Integer.to_string(byte_size(part))},
           {"content-type", type},
           {"content-range", "bytes #{a}-#{b}/#{size}"}
         ],
         body: part
       }}
    end
  end

  defp key_from(url) do
    %URI{path: "/" <> path} = URI.parse(url)
    [_bucket, key] = String.split(path, "/", parts: 2)
    URI.decode(key)
  end

  defp header(headers, name) do
    Enum.find_value(headers, fn {k, v} -> if String.downcase(to_string(k)) == name, do: to_string(v) end)
  end
end
