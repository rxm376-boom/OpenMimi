defmodule AutogenesisWeb.FontMirrorTest do
  @moduledoc """
  OUR OWN FONT SERVER (UX-AUDIT-12 M5 step 2). What these pin: a file is
  fetched from Google once, checked against the hash it is named by, kept,
  and served from then on without a fetch; only the shapes the mirror knows
  are ever fetched; the stylesheet's files point back at us; a refused fetch
  still serves what we keep; and the route answers cached for a year and
  readable from any page.
  """
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Plug.Conn

  alias Autogenesis.FontMirror

  @endpoint AutogenesisWeb.Endpoint

  @bytes "not really a font, but these bytes are what the hash names"

  setup do
    dir = Path.join(System.tmp_dir!(), "mimi-fonts-test-#{System.unique_integer([:positive])}")
    me = self()

    Application.put_env(:autogenesis, :font_cache_dir, dir)

    Application.put_env(:autogenesis, :font_fetcher, fn url, headers ->
      send(me, {:fetched, url, headers})

      cond do
        String.ends_with?(url, "/a/#{hash(@bytes)}.ttf") -> {:ok, @bytes}
        String.contains?(url, "/a/") -> {:ok, "something else entirely"}
        String.contains?(url, "googleapis.com/css2") -> {:ok, "@font-face{src:url(https://fonts.gstatic.com/s/rye/v15/r05XGLJT86YDFg.woff2)}"}
        String.contains?(url, "missing") -> :not_found
        true -> {:ok, "gstatic bytes"}
      end
    end)

    on_exit(fn ->
      Application.delete_env(:autogenesis, :font_fetcher)
      Application.delete_env(:autogenesis, :font_cache_dir)
      File.rm_rf(dir)
    end)

    :ok
  end

  defp hash(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)

  test "a file is fetched once, checked against its hash, and kept" do
    h = hash(@bytes)
    assert {:ok, @bytes} = FontMirror.file(h)
    assert_received {:fetched, "https://fonts.gstatic.com/s/a/" <> _, _}

    assert {:ok, @bytes} = FontMirror.file(h, allow_fetch: fn -> false end)
    refute_received {:fetched, _, _}
  end

  test "bytes that are not what the hash names are never served or kept" do
    other = String.duplicate("ab", 32)
    assert :error = FontMirror.file(other)
    assert :error = FontMirror.file(other)
    assert_received {:fetched, _, _}
    assert_received {:fetched, _, _}
  end

  test "only real shapes are ever fetched" do
    assert :not_found = FontMirror.file("../../etc/passwd")
    assert :not_found = FontMirror.file("abc")
    assert :not_found = FontMirror.gstatic("../secrets.ttf")
    assert :not_found = FontMirror.gstatic("rye/v15/file.exe")
    assert :not_found = FontMirror.css("url=https://evil.example", "https://api.test")
    refute_received {:fetched, _, _}

    assert {:ok, "gstatic bytes"} = FontMirror.gstatic("notosans/v30/o-0IIpQlx3QUlC5A4PNr5TRASf6M7Q.ttf")
    assert :not_found = FontMirror.gstatic("missing/v1/x.woff2")
  end

  test "a fetch the allowance refuses is :busy, and nothing is kept" do
    assert :busy = FontMirror.gstatic("rye/v15/a.woff2", allow_fetch: fn -> false end)
    assert {:ok, _} = FontMirror.gstatic("rye/v15/a.woff2")
  end

  test "the stylesheet's files point back at us, and it is asked for as a browser would" do
    assert {:ok, css} = FontMirror.css("family=Rye&display=swap", "https://api.test")
    assert css =~ "url(https://api.test/fonts/g/rye/v15/r05XGLJT86YDFg.woff2)"
    refute css =~ "gstatic"
    assert_received {:fetched, "https://fonts.googleapis.com/css2?family=Rye&display=swap", [{"user-agent", agent}]}
    assert agent =~ "Chrome"
  end

  test "the route: cached for a year, readable from any page, and a stylesheet served as CSS" do
    resp = get(build_conn(), "/fonts/a/#{hash(@bytes)}.ttf")
    assert resp.status == 200
    assert resp.resp_body == @bytes
    assert get_resp_header(resp, "cache-control") == ["public, max-age=31536000, immutable"]
    assert get_resp_header(resp, "access-control-allow-origin") == ["*"]
    assert ["font/ttf" <> _] = get_resp_header(resp, "content-type")

    assert get(build_conn(), "/fonts/g/rye/v15/r05XGLJT86YDFg.woff2") |> get_resp_header("content-type") |> hd() =~ "font/woff2"
    assert get(build_conn(), "/fonts/a/nothash.ttf").status == 404

    css = get(build_conn(), "/fonts/css2?family=Rye&display=swap")
    assert css.status == 200
    assert css.resp_body =~ "/fonts/g/rye/"
  end

  test "the public page links our stylesheet, never Google's" do
    source = File.read!("lib/autogenesis/public_page.ex")
    refute source =~ "fonts.googleapis.com"
    refute source =~ "fonts.gstatic.com"
    assert source =~ "/fonts/css2?"
  end
end
