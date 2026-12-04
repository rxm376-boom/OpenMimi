defmodule Autogenesis.Mailer do
  use Swoosh.Mailer, otp_app: :autogenesis

  def sender_address, do: Application.get_env(:autogenesis, :mail_from, "mimi@localhost")
end
