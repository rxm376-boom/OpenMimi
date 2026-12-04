defmodule AutogenesisWeb.MCPOAuthRoutes do
  @moduledoc false
  defmacro routes do
    quote do
      scope "/", AutogenesisWeb do
        get "/.well-known/oauth-protected-resource/mcp", MCPOAuthController, :resource_metadata
        get "/.well-known/oauth-protected-resource", MCPOAuthController, :resource_metadata
        get "/.well-known/oauth-authorization-server", MCPOAuthController, :authorization_metadata
        post "/oauth/token", MCPOAuthController, :token
        post "/oauth/register", MCPOAuthController, :register_client
        post "/oauth/revoke", MCPOAuthController, :revoke
        get "/oauth/sign-in.js", MCPOAuthController, :script
        get "/api/v1/connected-assistants", MCPOAuthController, :connections
        post "/api/v1/connected-assistants/disconnect", MCPOAuthController, :disconnect
        post "/api/v1/guest-assistants/pair", MCPOAuthController, :pair_guest
      end

      scope "/", AutogenesisWeb do
        pipe_through :browser
        get "/oauth/authorize", MCPOAuthController, :authorize
        post "/oauth/authorize", MCPOAuthController, :decide
        get "/oauth/app-session", MCPOAuthController, :app_csrf
        post "/oauth/app-session", MCPOAuthController, :app_session
        get "/oauth/guest-sign-in", MCPOAuthController, :guest_login
        post "/oauth/session", MCPOAuthController, :session
        post "/oauth/switch", MCPOAuthController, :switch
        post "/oauth/guest-session", MCPOAuthController, :guest_session
        get "/oauth/connections", MCPOAuthController, :manage
        post "/oauth/connections", MCPOAuthController, :remove
      end
    end
  end
end
