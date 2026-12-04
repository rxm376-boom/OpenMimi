defmodule AutogenesisWeb.MCPOAuthHTML do
  @moduledoc false
  use Phoenix.Component

  def page(assigns) do
    ~H"""
    <!doctype html>
    <html lang="en" data-look={if @dark, do: "dark", else: "light"}>
      <head>
        <meta charset="utf-8" /><meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="csrf-token" content={@csrf} />
        <title>Mimi · Personal agents</title>
        <style>
          @font-face { font-family: Montserrat; src: url("/fonts/mimi/Montserrat-Bold.woff") format("woff"); font-weight: 700 900; font-display: swap }
          @font-face { font-family: Roboto; src: url("/fonts/mimi/Roboto-Regular.woff") format("woff"); font-display: swap }
          :root { color-scheme: light; --ground:#f3f4f6; --card:#fff; --text:#14171b; --body:#2e3439; --muted:#666d74; --edge:#e5e7ea; --divider:#eceef0; --field:#d0d4d8; --ink:#2e7fa6; --sky:#87ceeb; --on-sky:#0b1220; --shadow:0 3px 14px #1018200a }
          [data-look=dark] { color-scheme:dark; --ground:#0c0d0f; --card:#17181b; --text:#f5f6f7; --body:#d9dce0; --muted:#9ea3aa; --edge:#26292e; --divider:#25272c; --field:#3a3d43; --ink:#87ceeb; --shadow:none }
          * { box-sizing:border-box }
          body { margin:0; background:var(--ground); color:var(--body); font:0.9375rem/1.5 Roboto, sans-serif; overflow-wrap:anywhere }
          main { width:min(100%,37rem); margin:clamp(1rem,6vh,3rem) auto; padding:0 1.5rem 2rem }
          h1,h2,button,summary,label { color:var(--text); font-family:Montserrat,sans-serif; font-weight:700 }
          h1 { margin:0 0 1rem; font-size:2rem; line-height:1.2 }
          h2 { font-size:1.0625rem; line-height:1.3 }
          .card { background:var(--card); border:1px solid var(--edge); border-radius:18px; padding:1.5rem; box-shadow:var(--shadow) }
          .card > :first-child,section h2 { margin-top:0 }
          .card > :last-child { margin-bottom:0 }
          p { margin:.5rem 0 1rem }
          .muted { color:var(--muted) }
          label { display:block; margin-bottom:1rem; font-size:.875rem }
          input:not([type=hidden]) { display:block; width:100%; margin:.375rem 0 0; padding:.7rem .875rem; color:var(--text); background:var(--card); border:1px solid var(--field); border-radius:12px; font:1rem Roboto,sans-serif }
          button, summary { font-size:.84375rem; cursor:pointer }
          button { padding:.55rem 1rem; min-height:38px; line-height:1.35; border-radius:999px; border:1px solid var(--edge); background:var(--card); margin:0 .25rem .375rem 0 }
          button.primary { color:var(--on-sky); background:var(--sky); border-color:var(--sky) }
          button.link { background:none; border-color:transparent; color:var(--ink) }
          button:hover, summary:hover { text-decoration:underline }
          :focus-visible { outline:2px solid var(--ink); outline-offset:3px }
          section + section,details { border-top:1px solid var(--divider); margin-top:1rem; padding-top:1rem }
          details > summary { color:var(--ink); margin-bottom:.5rem }
          li { margin:.375rem 0 }
          #mimi-status:empty { display:none }
          .switch-account { margin-top:1rem }
          @media(max-width:600px) { main { padding:0 1rem 1.5rem } h1 { font-size:1.375rem } .card { padding:1rem } }
        </style>
        <script :if={@screen == :guest_login} defer src="/oauth/sign-in.js">
        </script>
      </head>
      <body>
        <main>
          <%= case @screen do %>
            <% :guest_login -> %>
              <h1>Connect as an event guest</h1>
              <div class="card">
                <p>Open your event in Mimi and choose Connect your agent to get your guest connection code.</p>
                <form id="mimi-guest" data-return-to={@resume} method="post" action="/oauth/guest-session">
                  <label>Guest connection code <input name="code" required autocomplete="off" maxlength="24" /></label>
                  <button class="primary" type="submit">Continue as guest</button>
                </form>
                <a href={@resume}>Continue with a Mimi account</a>
                <p id="mimi-status" role="status"></p>
                <noscript>Enable JavaScript to connect as a guest.</noscript>
              </div>
            <% :consent -> %>
              <h1>Connect {@client} to Mimi?</h1>
              <div class="card">
                <p class="muted">This connection returns to <strong>{@callback}</strong>.</p>
                <p>Signed in as <strong>{@identity_label}</strong>.</p>
                <div :if={@personal_labels != []}>
                  <p :if={!@guest}>
                    Connect with your Mimi permissions to create and publish events, manage guests and messages, and use the app as you. Your role on each event still applies.
                  </p>
                  <p :if={@guest}>
                    Connect with your guest permissions to read, participate and chat in this event.
                  </p>
                  <details>
                    <summary>See these permissions</summary>
                    <ul>
                      <li :for={label <- @personal_labels}>{label}</li>
                    </ul>
                  </details>
                </div>
                <%= if length(@permission_labels) > 3 do %>
                  <p :if={@personal_labels == []}>
                    This agent can use the requested permissions within your role on each event.
                  </p>
                  <details>
                    <summary>
                      See the {length(@permission_labels)} permissions requested by {@client}
                    </summary>
                    <ul>
                      <li :for={label <- @permission_labels}>{label}</li>
                    </ul>
                  </details>
                <% else %>
                  <h2>Permissions requested by {@client}</h2>
                  <ul>
                    <li :for={label <- @permission_labels}>{label}</li>
                  </ul>
                <% end %>
                <p>You can disconnect it in Personal agents.</p>
                <form action="/oauth/authorize" method="post">
                  <input type="hidden" name="_csrf_token" value={@csrf} /><input
                    type="hidden"
                    name="request"
                    value={@ticket}
                  />
                  <button
                    :if={@personal_labels != []}
                    class="primary"
                    type="submit"
                    name="decision"
                    value="personal"
                  >
                    Connect with my {(@guest && "guest") || "Mimi"} permissions
                  </button>
                  <button
                    class={if @personal_labels == [], do: "primary"}
                    type="submit"
                    name="decision"
                    value="allow"
                  >
                    {if @personal_labels == [],
                      do: "Allow access",
                      else: "Use only the requested permissions"}
                  </button>
                  <button class="link" type="submit" name="decision" value="deny">Cancel</button>
                </form>
              </div>
            <% :manage -> %>
              <h1>Personal agents</h1>
              <div class="card">
                <p class="muted">Signed in as {@identity_label}.</p>
                <p :if={@assistants == []}>No connected agents yet.</p>
                <section :for={assistant <- @assistants}>
                  <h2>{assistant.name}</h2>
                  <ul>
                    <li :for={scope <- assistant.scopes}>
                      {Autogenesis.MCP.OAuth.scope_label(scope)}
                    </li>
                  </ul>
                  <form method="post" action="/oauth/connections">
                    <input type="hidden" name="_csrf_token" value={@csrf} /><input
                      type="hidden"
                      name="client_id"
                      value={assistant.client_id}
                    />
                    <button type="submit">Disconnect</button>
                  </form>
                </section>
              </div>
            <% :error -> %>
              <h1>Couldn’t connect this assistant</h1>
              <div class="card">{@reason}</div>
          <% end %>
          <form
            :if={@screen in [:consent, :manage]}
            class="switch-account"
            method="post"
            action="/oauth/switch"
          >
            <input type="hidden" name="_csrf_token" value={@csrf} />
            <input type="hidden" name="return_to" value={@return_to} />
            <button class="link" type="submit">Use a different account or guest</button>
          </form>
        </main>
      </body>
    </html>
    """
  end
end
