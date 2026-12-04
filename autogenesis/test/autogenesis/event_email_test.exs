defmodule Autogenesis.EventEmailTest do
  @moduledoc """
  VISUAL-PLAN §2 — every email ABOUT AN EVENT is signed by the event.

  Both halves matter, and the subject line matters more: the header image is
  what a person sees after they open the mail, and the subject is what they see
  in a list of forty other things. "Mimi: 3 days to go" names the product;
  "Friendsgiving: 3 days to go" names the plan, which is the only question
  anyone asks of a subject line.

  `deliver/5` returns the built email, so these assert on the real messages the
  notifier produces rather than on a private template function.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Accounts.UserNotifier
  alias Autogenesis.Sandbox.Build
  alias Autogenesis.ShareCard

  @url "https://mimi.example/#/e/abc"
  @band ~s|background-color:#87CEEB;padding:28px 40px|

  defp header, do: ShareCard.email_image_url(%Build{id: 7})

  describe "the signed header token" do
    test "round-trips a build id, from a struct or a bare id" do
      from_struct = ShareCard.email_image_url(%Build{id: 4242})
      from_id = ShareCard.email_image_url(4242)

      assert from_struct == from_id
      assert from_struct =~ "/share/email/"
      assert String.ends_with?(from_struct, ".png")

      token =
        from_struct
        |> String.split("/share/email/")
        |> List.last()
        |> String.replace_suffix(".png", "")

      assert {:ok, 4242} = ShareCard.email_build_id(token)
    end

    test "is a picture key, never an access key" do
      # An email client fetches images with no credentials (Gmail proxies them
      # anonymously), so this had to be a bearer URL — and a bearer URL that was
      # ALSO the share token would hand out access to the event itself.
      assert {:error, _} = ShareCard.email_build_id("not-a-token")
      assert {:error, _} = ShareCard.email_build_id("")
      assert {:error, _} = ShareCard.email_build_id(nil)
      refute ShareCard.email_image_url(%Build{id: 1}) == ShareCard.email_image_url(%Build{id: 2})
    end

    test "a caller with nothing to sign gets nothing, not a broken url" do
      assert is_nil(ShareCard.email_image_url(nil))
      assert is_nil(ShareCard.email_image_url("7"))
    end
  end

  describe "the invitation" do
    defp invite(opts) do
      {:ok, email} =
        UserNotifier.deliver_participant_invite("guest@example.com", "Sam's 30th", @url, opts)

      email
    end

    test "leads with the event's card, not with the Mimi band" do
      html = invite(header_image: header()).html_body

      assert html =~ ~s|<img src="#{header()}"|
      refute html =~ @band
    end

    test "keeps the Mimi band when no event image is passed" do
      html = invite([]).html_body

      assert html =~ @band
      refute html =~ "/share/email/"
    end

    test "constrains the image so it cannot overflow the column" do
      html = invite(header_image: header()).html_body

      assert html =~ "max-width:100%"
      assert html =~ ~s|width="480"|
    end

    test "does not tell the guest their link expires shortly" do
      # The default note is a LOGIN link's disclaimer, and is simply false of an
      # invitation: its link neither expires soon nor works once.
      html = invite(header_image: header()).html_body

      refute html =~ "expires shortly"
      assert html =~ "yours to keep"
    end

    test "still names Mimi where someone is actually reading" do
      assert invite(header_image: header()).html_body =~ "mimi.example"
    end

    test "the plain-text part still carries the link and the event" do
      email = invite(header_image: header())

      assert email.text_body =~ @url
      assert email.subject =~ "Sam's 30th"
    end
  end

  describe "a blast to a guest" do
    test "wears the event" do
      {:ok, email} =
        UserNotifier.deliver_participant_notification(
          "guest@example.com",
          "Friendsgiving: bring a dish",
          "We're set for Thursday.",
          "https://mimi.example/eu/tok",
          header_image: header()
        )

      assert email.html_body =~ ~s|<img src="#{header()}"|
      refute email.html_body =~ @band
    end

    test "falls back to the Mimi band when the caller has no event image" do
      {:ok, email} =
        UserNotifier.deliver_participant_notification(
          "guest@example.com",
          "An update",
          "Hello.",
          "https://mimi.example/eu/tok"
        )

      assert email.html_body =~ @band
    end
  end

  describe "an alert to an account holder" do
    test "wears the event" do
      {:ok, email} =
        UserNotifier.deliver_notification(
          "host@example.com",
          "Friendsgiving: 3 days to go",
          "Two people still haven't answered.",
          "https://mimi.example/eu/tok",
          header_image: header()
        )

      assert email.html_body =~ ~s|<img src="#{header()}"|
      refute email.html_body =~ @band
    end

    test "an alert with no event behind it keeps the Mimi band" do
      {:ok, email} =
        UserNotifier.deliver_notification("host@example.com", "Mimi alert", "Something happened.")

      assert email.html_body =~ @band
    end
  end

  describe "the invitation says who, when and where (UX-AUDIT H4)" do
    test "the host is named in the sentence, the subject and the sender line" do
      email =
        invite(
          host: "Sam",
          date_and_time: "Saturday, Oct 12 · 7 PM",
          place: "at Rosa's"
        )

      assert email.subject == "Sam invited you to Sam's 30th"
      assert email.text_body =~ "Sam invited you to Sam's 30th – Saturday, Oct 12 · 7 PM at Rosa's."
      assert {"Sam via Mimi", "mimi@localhost"} = email.from
    end

    test "with nothing known it still reads as a sentence, from Mimi" do
      email = invite([])

      assert email.text_body =~ "Your host invited you to Sam's 30th. No account needed"
      refute email.text_body =~ "–  ."
      assert {"Mimi", _} = email.from
    end

    test "a name that tries to be a header is flattened to one plain line" do
      {name, _} = invite(host: "Sam\r\nBcc: <x@y.z>\"Evil").from
      refute name =~ ~r/[\r\n<>"]/
      assert String.ends_with?(name, " via Mimi")
    end
  end

  describe "a guest's confirmation (UX-AUDIT M1)" do
    defp confirmation(opts) do
      {:ok, email} =
        UserNotifier.deliver_guest_confirmation(
          "guest@example.com",
          "Sam's 30th",
          "You're going to Sam's 30th – Saturday, Oct 12 · 7 PM at Rosa's.",
          @url <> "?invite=48213",
          opts
        )

      email
    end

    test "wears the event, and the button carries the code" do
      email = confirmation(code: "48213", header_image: header(), from_name: "Sam")

      assert email.html_body =~ ~s|<img src="#{header()}"|
      refute email.html_body =~ @band
      assert email.html_body =~ "?invite=48213"
      assert email.text_body =~ "48213"
      assert email.subject == "Sam's 30th"
      assert {"Sam via Mimi", _} = email.from
    end

    test "never says page or identity" do
      email = confirmation(code: "48213")
      refute email.text_body =~ ~r/\bpage\b/i
      refute email.text_body =~ ~r/identity/i
    end
  end

  describe "platform mail is still Mimi's own" do
    test "an account email keeps the Mimi band" do
      # These really are Mimi speaking, to someone about their account. There is
      # no event to sign them.
      #
      # `deliver_update_email_instructions/2` rather than the sign-in mail:
      # sign-in goes through `deliver_returning_meta/4`, which returns the
      # PROVIDER metadata (Resend's message id) so an auth attempt can be
      # correlated with delivery webhooks — not the email.
      {:ok, email} =
        UserNotifier.deliver_update_email_instructions(
          %Autogenesis.Accounts.User{email: "a@example.com"},
          @url
        )

      assert email.html_body =~ @band
      refute email.html_body =~ "/share/email/"
    end
  end
end
