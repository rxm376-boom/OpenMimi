defmodule AutogenesisWeb.FrontendOrigins do
  @moduledoc false

  def allowed do
    uri = Application.fetch_env!(:autogenesis, :urls) |> Keyword.fetch!(:frontend) |> URI.parse()
    origin = URI.to_string(%{uri | path: nil, query: nil, fragment: nil})
    host = Regex.escape(uri.host)
    base_port = uri.port
    port = if {uri.scheme, base_port} in [{"https", 443}, {"http", 80}], do: "", else: ":#{base_port}"
    [
      origin,
      Regex.compile!("^#{Regex.escape(uri.scheme)}://[a-z0-9-]+\\.#{host}#{port}$", "i")
    ] ++ (if uri.host == "localhost", do: [~r{^http://localhost(:\d+)?$}], else: []) ++ Application.get_env(:autogenesis, :staging_web_origins, [])
  end
end
