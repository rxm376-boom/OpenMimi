defmodule Autogenesis.Moderation.ReportMail do
  @moduledoc """
  MODERATION-PLAN — every NEW report is emailed to the platform's reviewer.

  There is no admin review surface (owner decision, Sep 16 2026: "for now…
  review them in email"), so this mail is the platform queue's only reader.
  It carries everything needed to judge the report without opening the
  database: what was reported and its words as they read at the time, why,
  which event, who wrote it, what kind of person reported it, and whether the
  event's hosts were also given it on their desk.

  THE ADDRESS IS CONFIG (`config :autogenesis, :moderation_email`), defaulting
  to the owner's. It is internal mail to the platform's own reviewer, never to
  a host or a guest, so it may name accounts; it never names a guest reporter
  beyond "a guest", which is all the platform knows.

  Best effort and never in the reporter's way: everything is read in the
  caller, the send runs in a Task, and any failure is a log line. A report
  already saved is not lost because a mail did not go.
  """

  import Swoosh.Email
  require Logger

  alias Autogenesis.Moderation.ContentReport

  @default_to "moderation@localhost"

  @doc "Where reports go."
  def recipient, do: Application.get_env(:autogenesis, :moderation_email, @default_to)

  @doc "Email a newly saved report. Returns :ok whatever happens."
  def notify(%ContentReport{} = report) do
    email = build(report)

    if Application.get_env(:autogenesis, :moderation_email_sync, false) do
      send_now(email, report)
    else
      Task.start(fn -> send_now(email, report) end)
    end

    :ok
  rescue
    e ->
      Logger.warning("ReportMail: could not prepare report #{report.id}: #{Exception.message(e)}")
      :ok
  end

  def notify(_), do: :ok

  defp send_now(email, report) do
    ok? =
      case Autogenesis.Mailer.deliver(email) do
        {:ok, _} ->
          true

        other ->
          Logger.warning("ReportMail: report #{report.id} not delivered: #{inspect(other)}")
          false
      end

    track(report, ok?)
  rescue
    e ->
      Logger.warning("ReportMail: report #{report.id} crashed: #{Exception.message(e)}")
      track(report, false)
  end

  # Whether the reviewer's copy actually left – a report nobody was emailed
  # about is one nobody will read.
  defp track(report, ok?) do
    Autogenesis.Funnel.track("report_emailed", %{
      build_id: report.build_id,
      props: %{"kind" => report.kind, "sent" => ok?, "reason" => report.reason || "none"}
    })
  end

  @doc false
  # Public for tests: the email a report produces.
  def build(%ContentReport{} = r) do
    event = event_line(r.build_id)
    what = kind_word(r.kind)

    lines =
      [
        {"Report", "##{r.id}"},
        {"What", what},
        {"Reason", r.reason || "none given"},
        {"Event", event},
        {"Written by", author(r)},
        {"Reported by", reporter(r)},
        {"On the hosts' desk", hosts_line(r)},
        {"Words", r.excerpt},
        {"Link", r.target_url}
      ]
      |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)

    text =
      Enum.map_join(lines, "\n", fn {k, v} -> "#{k}: #{v}" end) <>
        "\n\nReports stay pending in content_reports (id #{r.id}) until someone marks them."

    html =
      "<table style=\"font-family:-apple-system,Segoe UI,Roboto,Helvetica,Arial,sans-serif;font-size:14px;border-collapse:collapse\">" <>
        Enum.map_join(lines, "", fn {k, v} ->
          "<tr><td style=\"padding:4px 12px 4px 0;color:#666;vertical-align:top;white-space:nowrap\">#{esc(k)}</td>" <>
            "<td style=\"padding:4px 0;white-space:pre-wrap\">#{esc(v)}</td></tr>"
        end) <>
        "</table><p style=\"font-family:sans-serif;font-size:12px;color:#888\">Reports stay pending in content_reports (id #{r.id}) until someone marks them.</p>"

    new()
    |> to(recipient())
    |> from({"Mimi reports", Autogenesis.Mailer.sender_address()})
    |> subject("Report: #{what}#{if r.reason, do: " (#{r.reason})", else: ""} – #{event}")
    |> text_body(text)
    |> html_body(html)
  end

  defp kind_word("chat_message"), do: "a chat message"
  defp kind_word("direct_message"), do: "a direct message"
  defp kind_word(k) when is_binary(k), do: String.replace(k, "_", " ")
  defp kind_word(_), do: "content"

  defp event_line(nil), do: "no event (direct message)"

  defp event_line(build_id) do
    case Autogenesis.Sandbox.get_build(build_id) do
      %{title: t} when is_binary(t) and t != "" -> "#{t} (##{build_id})"
      _ -> "event ##{build_id}"
    end
  end

  defp author(%ContentReport{reported_key: nil}), do: nil

  defp author(%ContentReport{reported_key: key}) do
    case Integer.parse(key) do
      {id, ""} ->
        case Autogenesis.Accounts.get_user(id) do
          %{} = u -> "#{Autogenesis.Accounts.User.signature_name(u)} – account ##{id} (#{u.email})"
          _ -> "account ##{id}"
        end

      _ ->
        if key == "mimi", do: "Mimi (host-approved words)", else: "a guest (#{key})"
    end
  end

  defp reporter(%ContentReport{reporter_id: id}) when is_integer(id) do
    case Autogenesis.Accounts.get_user(id) do
      %{} = u -> "account ##{id} (#{u.email})"
      _ -> "account ##{id}"
    end
  end

  defp reporter(%ContentReport{reporter_token: t}) when is_binary(t), do: "a guest"
  defp reporter(_), do: "unknown"

  defp hosts_line(%ContentReport{kind: "chat_message", host_status: nil}), do: "yes"
  defp hosts_line(%ContentReport{kind: "chat_message", host_status: "platform_only"}), do: "no – the message is a host's or Mimi's"
  defp hosts_line(_), do: nil

  defp esc(v), do: v |> to_string() |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
end
