defmodule Autogenesis.MediaExportTest do
  @moduledoc """
  Saving what an event left behind (owner, Sep 16 2026).

  The zip is written by hand as it streams, so the one thing worth pinning is
  that what the controller writes — local header, bytes, data descriptor, then
  the central directory and the end record — is an archive a real unzipper
  opens, with every name and every byte intact. Erlang's own `:zip` is the
  unzipper, so this is not the writer checking itself.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.MediaExport
  alias AutogenesisWeb.{AlbumZipController, FileController}

  # Exactly the byte sequence `AlbumZipController.write_zip/2` produces.
  defp archive(files) do
    {body, central, offset} =
      Enum.reduce(files, {[], [], 0}, fn {name, bytes}, {body, central, offset} ->
        header = MediaExport.local_header(name)
        crc = :erlang.crc32(bytes)
        size = byte_size(bytes)
        chunk = [header, bytes, MediaExport.data_descriptor(crc, size)]

        {[body, chunk], [central, MediaExport.central_entry(name, crc, size, offset)],
         offset + byte_size(header) + size + 16}
      end)

    cd = IO.iodata_to_binary(central)
    IO.iodata_to_binary([body, cd, MediaExport.end_record(length(files), byte_size(cd), offset)])
  end

  describe "the zip" do
    test "opens, with every name and byte intact" do
      files = [
        {"Maya's 30th 001.jpg", :crypto.strong_rand_bytes(5_000)},
        {"Maya's 30th 002.mp4", :crypto.strong_rand_bytes(70_000)},
        {"Taco night 🎉 003.png", <<1, 2, 3>>}
      ]

      assert {:ok, out} = :zip.unzip(archive(files), [:memory])

      assert Enum.sort(for {n, b} <- out, do: {to_string(n), b}) ==
               Enum.sort(for {n, b} <- files, do: {n, b})
    end

    test "an event with nothing to save is still a valid, empty archive" do
      assert {:ok, []} = :zip.unzip(archive([]), [:memory])
    end
  end

  describe "the link" do
    test "round-trips the event and the viewer, and hides the viewer" do
      url = MediaExport.zip_url(42, "guest-token-abc")
      token = url |> URI.parse() |> Map.get(:query) |> URI.decode_query() |> Map.fetch!("t")

      refute url =~ "guest-token-abc"
      assert {:ok, 42, "guest-token-abc"} = MediaExport.verify(token)
      assert :error = MediaExport.verify("nope")
    end
  end

  describe "one picture" do
    test "an upload is its own original, sent as an attachment" do
      url = "https://api.example.com/files/prompt-uploads/7/0f8fad5b-d9cb-469f-a165-70867728950e-IMG_1.jpg?w=640"
      assert {:ok, link} = MediaExport.download_for(url)
      q = link |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert q == %{"download" => "1"}
    end

    test "somebody else's picture is handed back as it is, and junk is refused" do
      assert {:ok, "https://example.org/a.jpg"} = MediaExport.download_for("https://example.org/a.jpg")
      assert {:error, _} = MediaExport.download_for("javascript:alert(1)")
      assert {:error, _} = MediaExport.download_for(nil)
    end

    test "the file keeps the name it was uploaded with" do
      assert FileController.download_name("prompt-uploads/7/0f8fad5b-d9cb-469f-a165-70867728950e-IMG_1.jpg") ==
               "IMG_1.jpg"
    end
  end

  describe "names" do
    test "a title becomes a file name every OS accepts" do
      assert MediaExport.safe_name("Maya's 30th: the \"big\" one / part 2") == "Maya's 30th the big one  part 2"
      assert MediaExport.safe_name("   ") == "Event"
      assert MediaExport.safe_name(nil) == "Event"
    end

    test "the attachment header carries the real name and a plain fallback" do
      h = AlbumZipController.disposition("Taco night 🎉.zip")
      assert h =~ ~s(filename="Taco night .zip")
      assert h =~ "filename*=UTF-8''Taco%20night%20%F0%9F%8E%89.zip"
    end
  end
end
