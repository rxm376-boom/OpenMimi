defmodule Autogenesis.MimiStarTest do
  @moduledoc """
  THE MIMI STAR OUTSIDE THE APP (owner, Sep 24 2026): the calm star in its
  disc beside the words Mimi wrote – in an email, and as the icon of her web
  push. Only where a sender DECLARED the words hers (`written_by` on a send
  she drafted, the reserved sender on her chat post); never read off the text,
  because a host can type "Mimi:" and a guest can be called Mimi.

  No database: every function here is pure, or delivers through Swoosh's test
  adapter to this process.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Attribution, BuildMessages, ChatDelivery, Notifications, Push}
  alias Autogenesis.Accounts.UserNotifier

  @star "/icons/mimi-star-192.png"

  describe "whose words these are" do
    test "a send Mimi drafted, and her post in the chat" do
      assert Attribution.from_mimi?(%{"written_by" => "mimi"})
      assert Attribution.from_mimi?(%{"sender" => "mimi", "kind" => "chat"})
    end

    test "a host's words, a path that says nothing, and no data at all are not hers" do
      refute Attribution.from_mimi?(%{"written_by" => "host"})
      refute Attribution.from_mimi?(%{"kind" => "chat", "build_id" => "3"})
      refute Attribution.from_mimi?(nil)
      refute Attribution.from_mimi?("Mimi, for Sam: see you there")
    end

    test "the star is served from the web app's root, which every deploy keeps" do
      assert String.ends_with?(Attribution.mimi_star_url(), @star)

      # The picture itself is the app's (tool/mimi_star.py draws it); checked
      # when the app sits beside the server, as it does here.
      front = Path.expand("../autogenesis_frontend", File.cwd!())
      if File.dir?(front), do: assert(File.exists?(Path.join(front, "web/icons/mimi-star-192.png")))
    end
  end

  describe "the web push" do
    test "Mimi's push wears her star, beside the link and the collapse tag" do
      m = Push.message("tok", "Taco night", "Mimi, for Sam: 2 days to go", tag: "t1", link: "https://x/e", data: %{"written_by" => "mimi"})

      assert m.webpush.notification.icon =~ @star
      assert m.webpush.fcm_options.link == "https://x/e"
      assert m.webpush.headers["Topic"] == "t1"
      assert m.notification == %{title: "Taco night", body: "Mimi, for Sam: 2 days to go"}
    end

    test "a host's push keeps the browser's default icon" do
      m = Push.message("tok", "Taco night", "Sam: bring chairs", link: "https://x/e", data: %{"kind" => "notification"})
      refute get_in(m, [:webpush, :notification])
    end

    test "the delivery's route keeps saying the words are Mimi's on the way to the device" do
      assert Notifications.push_route(%{build_id: 4, data: %{"written_by" => "mimi"}})["written_by"] == "mimi"
      refute Map.has_key?(Notifications.push_route(%{build_id: 4, data: %{"kind" => "x"}}), "written_by")
    end

    test "a chat push is Mimi's by the reserved sender, never by a name" do
      mimi = %{actor_token: BuildMessages.mimi_token(), actor_name: "Mimi"}
      guest_called_mimi = %{actor_token: "p_8f2c", actor_name: "Mimi"}

      assert ChatDelivery.chat_push_data(7, mimi)["sender"] == "mimi"
      refute Map.has_key?(ChatDelivery.chat_push_data(7, guest_called_mimi), "sender")
      assert ChatDelivery.chat_push_data(7, guest_called_mimi) == %{"kind" => "chat", "build_id" => "7"}
    end
  end

  describe "the email" do
    test "Mimi's words to a guest open with her star" do
      {:ok, email} =
        UserNotifier.deliver_participant_notification("g@example.com", "Taco night", "Mimi, for Sam: 2 days to go", "https://x/u", from_mimi: true)

      assert email.html_body =~ ~s(<img src="#{Attribution.mimi_star_url()}" width="28" height="28")
      # The picture leads the words; the plain-text copy is untouched.
      refute email.text_body =~ "mimi-star"
    end

    test "Mimi's words to an account holder open with her star too" do
      {:ok, email} = UserNotifier.deliver_notification("a@example.com", "Taco night", "Mimi, for Sam: 2 days to go", nil, from_mimi: true)
      assert email.html_body =~ @star
    end

    test "a host's own words never wear it – even when they start with her name" do
      {:ok, email} = UserNotifier.deliver_participant_notification("g@example.com", "Taco night", "Mimi: bring chairs", "https://x/u")
      refute email.html_body =~ "mimi-star"

      {:ok, email} = UserNotifier.deliver_notification("a@example.com", "Taco night", "Bring chairs", nil, from_mimi: false)
      refute email.html_body =~ "mimi-star"
    end
  end
end
