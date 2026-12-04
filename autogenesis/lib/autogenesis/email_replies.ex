defmodule Autogenesis.EmailReplies do
  @moduledoc """
  UX-AUDIT M2 — A REPLY TO AN EVENT EMAIL REACHES THE HOST.

  Every event email came from `mimi@localhost` with no Reply-To, so a
  guest who pressed Reply ("Can I bring my kid?") wrote to an address nobody
  reads. For a guest who only knows the event by email, Reply is THE way to
  talk to the host; the host never learned the question was asked and the
  guest thought they had been ignored.

  So a guest-facing email now says where a reply goes:

    * by default, back into Mimi — a short signed address per guest and event
      (`r<build>.<who>.<sig>@<reply domain>`), received by Resend and posted to
      `/webhooks/resend` as `email.received`. The reply lands in the hosts'
      bell and on the desk as that guest's words, with their address to answer;
    * or, when the host turns on "Send replies to my email", straight to the
      owner's own inbox (which shows the guest their address — hence a switch).

  NOTHING CHANGES UNTIL THE REPLY DOMAIN IS SET. `:reply_domain` (env
  `REPLY_DOMAIN`) is nil by default, and then `reply_to/2` answers nil for the
  Mimi route and every email goes out exactly as before. Turning it on is an
  MX record on that domain pointing at Resend, plus the webhook subscribed to
  `email.received` — the owner's step, named in the audit.

  The address is SHORT on purpose: an email address's local part may be 64
  characters, and a Phoenix token is not. `who` is `p<participant id>` or
  `u<account id>`, and the signature is an HMAC over build and who, so an
  address cannot be guessed or retargeted.
  """

  require Logger

  alias Autogenesis.{Repo, Sandbox}
  alias Autogenesis.Sandbox.Participant

  @store_key "reply_route"
  @sig_len 10
  @max_text 1_200

  # ── where a reply goes ─────────────────────────────────────────────────────

  @doc "The receiving domain, or nil when replies into Mimi are not set up."
  def domain do
    case Application.get_env(:autogenesis, :reply_domain) do
      d when is_binary(d) and d != "" -> d
      _ -> nil
    end
  end

  @doc """
  The Reply-To for an email about this event to this member (an account id
  as a string, or a participant token), or nil to send as before.
  """
  def reply_to(build, member_key) do
    build = if is_integer(build), do: Sandbox.get_build(build), else: build

    cond do
      is_nil(build) -> nil
      to_host?(build.id) -> host_email(build)
      is_nil(domain()) -> nil
      true -> address(build.id, member_key)
    end
  rescue
    _ -> nil
  end

  @doc """
  `reply_to/2` FOR A WHOLE SEND. The host's switch, their address and the
  signing domain are facts about the EVENT, so they are read once here rather
  than per recipient – a 500-person blast was paying two queries a head for
  the same three answers (audit review, Sep 19 2026).

  Returns a function of one argument: a participant struct (no query at all –
  the caller already holds the row) or a member key, as `reply_to/2` takes.
  """
  def reply_to_for(build) do
    build = if is_integer(build), do: Sandbox.get_build(build), else: build

    cond do
      is_nil(build) ->
        fn _ -> nil end

      to_host?(build.id) ->
        host = host_email(build)
        fn _ -> host end

      is_nil(domain()) ->
        fn _ -> nil end

      true ->
        id = build.id
        fn subject -> address_for(id, subject) end
    end
  rescue
    _ -> fn _ -> nil end
  end

  defp address_for(build_id, %Participant{id: id}) when is_integer(id) do
    who = "p#{id}"
    "r#{build_id}.#{who}.#{sign(build_id, who)}@#{domain()}"
  end

  defp address_for(build_id, key), do: address(build_id, key)

  @doc "Has the host chosen to have replies go to their own inbox?"
  def to_host?(build_id) when is_integer(build_id),
    do: match?(%{"to_host" => true}, Sandbox.Store.get_raw(build_id, @store_key, nil))

  def to_host?(_), do: false

  @doc "The host's switch: replies to their own email, or into Mimi."
  def set_to_host(build_id, on?) when is_integer(build_id) and is_boolean(on?) do
    Sandbox.Store.put_quiet(build_id, @store_key, %{"to_host" => on?})
    :ok
  end

  @doc false
  def address(build_id, member_key) do
    case who(build_id, member_key) do
      nil -> nil
      w -> "r#{build_id}.#{w}.#{sign(build_id, w)}@#{domain()}"
    end
  end

  defp who(build_id, key) do
    key = to_string(key)

    case Integer.parse(key) do
      {uid, ""} ->
        "u#{uid}"

      _ ->
        case Autogenesis.Participants.get(build_id, key) do
          %Participant{id: id} -> "p#{id}"
          _ -> nil
        end
    end
  end

  defp sign(build_id, who) do
    :crypto.mac(:hmac, :sha256, secret(), "reply:#{build_id}:#{who}")
    |> Base.encode32(case: :lower, padding: false)
    |> binary_part(0, @sig_len)
  end

  defp secret, do: AutogenesisWeb.Endpoint.config(:secret_key_base) || "mimi"

  defp host_email(build) do
    case Repo.get(Autogenesis.Accounts.User, build.owner_id) do
      %{email: e} when is_binary(e) and e != "" -> e
      _ -> nil
    end
  end

  # ── a reply arriving ───────────────────────────────────────────────────────

  @doc """
  An `email.received` webhook's `data`. Finds the one recipient that is ours,
  checks its signature, fetches the body from Resend, and tells the hosts.
  `:ok` whatever happens – a webhook is never failed over a reply.
  """
  def handle_received(%{} = data) do
    with {build_id, who} <- ours(List.wrap(data["to"]) ++ List.wrap(data["received_for"])),
         %{} = build <- Sandbox.get_build(build_id),
         true <- Autogenesis.SpamGuard.allow?({:email_reply, build_id}, [{30, 3_600}]),
         {:ok, text} <- fetch_text(data["email_id"]) do
      deliver(build, who, data["from"], clean(text))
    else
      _ -> :ok
    end
  rescue
    e ->
      Logger.warning("EmailReplies: dropped an inbound reply: #{Exception.message(e)}")
      :ok
  end

  def handle_received(_), do: :ok

  @doc false
  # `{build_id, who}` for the first recipient address this platform signed.
  def ours(addresses) do
    Enum.find_value(addresses, fn a ->
      local = a |> to_string() |> String.downcase() |> String.split("@") |> hd() |> String.replace(~r/^.*</, "")

      case Regex.run(~r/^r(\d+)\.([pu]\d+)\.([a-z2-7]{#{@sig_len}})$/, local) do
        [_, b, w, sig] ->
          build_id = String.to_integer(b)
          if Plug.Crypto.secure_compare(sig, sign(build_id, w)), do: {build_id, w}, else: nil

        _ ->
          nil
      end
    end)
  end

  @doc false
  # The reply without the message it quotes: mail clients put the new words
  # first and the old email under "On … wrote:" or a run of ">" lines.
  def clean(text) when is_binary(text) do
    text
    |> String.replace("\r\n", "\n")
    |> String.split("\n")
    |> Enum.take_while(fn line ->
      not (String.starts_with?(line, ">") or
             Regex.match?(~r/^\s*On .{3,200} wrote:\s*$/, line) or
             String.starts_with?(line, "-----Original Message-----") or
             String.starts_with?(line, "________________________________"))
    end)
    |> Enum.join("\n")
    |> String.trim()
    |> String.slice(0, @max_text)
  end

  def clean(_), do: ""

  defp deliver(_build, _who, _from, ""), do: :ok

  # UX-AUDIT-2 M5: a reply is the guest's words to the host, so it lands in
  # their thread (`HostMessages`) – the hosts' bell, a desk row until somebody
  # answers, and an answer that goes back to them by email with this same
  # Reply-To. It used to be a bell line with an address to write back to by
  # hand, and nothing on the desk.
  defp deliver(build, who, _from, text) do
    case member_key(build.id, who) do
      key when is_binary(key) ->
        Autogenesis.HostMessages.ask(build, key, name_of(build.id, who), text, "email_reply")

      _ ->
        :ok
    end

    Autogenesis.Funnel.track("email_reply_received", %{build_id: build.id, props: %{"who" => String.first(who)}})
    :ok
  end

  defp member_key(_build_id, "u" <> id), do: id

  defp member_key(build_id, "p" <> id) do
    case Repo.get(Participant, String.to_integer(id)) do
      %Participant{build_id: ^build_id, token: t} -> t
      _ -> nil
    end
  end

  defp member_key(_, _), do: nil

  defp name_of(build_id, "p" <> id) do
    case Repo.get(Participant, String.to_integer(id)) do
      %Participant{build_id: ^build_id, name: n} -> n
      _ -> nil
    end
  end

  defp name_of(_build_id, "u" <> id) do
    case Repo.get(Autogenesis.Accounts.User, String.to_integer(id)) do
      %{} = u -> Autogenesis.Accounts.User.signature_name(u)
      _ -> nil
    end
  end

  defp name_of(_, _), do: nil

  defp fetch_text(id) when is_binary(id) do
    key = Application.get_env(:autogenesis, Autogenesis.Mailer)[:api_key]

    case Req.get("https://api.resend.com/emails/receiving/#{id}", auth: {:bearer, key}, retry: false) do
      {:ok, %{status: 200, body: %{} = body}} ->
        text = body["text"] || html_to_text(body["html"])
        if is_binary(text), do: {:ok, text}, else: :error

      _ ->
        :error
    end
  end

  defp fetch_text(_), do: :error

  defp html_to_text(html) when is_binary(html) do
    html
    |> String.replace(~r/<br\s*\/?>|<\/p>|<\/div>/i, "\n")
    |> String.replace(~r/<[^>]+>/, "")
    |> String.replace("&nbsp;", " ")
  end

  defp html_to_text(_), do: nil
end
