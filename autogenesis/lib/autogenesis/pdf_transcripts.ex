defmodule Autogenesis.PdfTranscripts do
  @moduledoc """
  Upload-time PDF transcription cache.

  The build loop is Cerebras-only and neither Cerebras model reads PDF
  document blocks — so a PDF's CONTENT reaches the build as text, transcribed
  ONCE per file by Haiku (which reads PDFs natively: text, tables, scanned
  pages, figures) and cached here. This keeps the build loop pure Cerebras,
  makes the document's content deterministic across every build/evolve that
  uses it, and is cheaper than the old way (the raw base64 PDF used to ride
  along on every tool-loop turn).

  Keyed by the file's hosted URL (stable per upload). Failures are NOT cached,
  so a transient API error retries on the next build.
  """
  use GenServer
  require Logger

  @table :pdf_transcripts

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    :ets.new(@table, [:set, :public, :named_table, read_concurrency: true])
    {:ok, nil}
  end

  @doc """
  The cached transcript for this PDF, transcribing on first sight.
  Returns {:ok, markdown} | {:error, reason}.
  """
  def get_or_transcribe(url, b64_data, name) when is_binary(url) do
    key = :crypto.hash(:sha256, url) |> Base.encode16(case: :lower)

    case :ets.lookup(@table, key) do
      [{^key, transcript}] ->
        {:ok, transcript}

      [] ->
        case Autogenesis.AI.transcribe_pdf(b64_data, name) do
          {:ok, transcript} ->
            :ets.insert(@table, {key, transcript})
            {:ok, transcript}

          {:error, reason} = err ->
            Logger.warning("PDF transcription failed for #{inspect(name)}: #{inspect(reason)}")
            err
        end
    end
  end

  def get_or_transcribe(_url, _b64, _name), do: {:error, :invalid_url}
end
