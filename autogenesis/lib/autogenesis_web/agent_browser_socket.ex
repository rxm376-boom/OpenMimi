defmodule AutogenesisWeb.AgentBrowserSocket do
  @moduledoc """
  Mimi's native user and event channels under a delegated account. The socket
  transport rechecks authority before dispatching incoming events or forwarding
  data to the browser. An idle connection also closes on expiry or revocation.
  """
  use Phoenix.Socket
  alias Autogenesis.AgentBrowser

  channel("user:*", AutogenesisWeb.UserChannel)
  channel("build:*", AutogenesisWeb.BuildChannel)

  # The real bearer arrives only in Phoenix's standard WebSocket subprotocol
  # header. No URL parameter or normal account token can open this transport.
  @impl true
  def connect(_params, socket, %{auth_token: token}) when is_binary(token) do
    with {:ok, ctx} <- AgentBrowser.authenticate(token) do
      {:ok, socket |> assign(:user_id, ctx.user) |> assign(:agent_browser, ctx)}
    end
  end

  def connect(_, _, _), do: :error

  @impl true
  def id(socket), do: "user_socket:#{socket.assigns.user_id}"

  defoverridable init: 1, handle_in: 2, handle_info: 2

  @impl true
  def init(state) do
    Process.send_after(self(), :check_agent_browser, 1000)
    super(state)
  end

  @impl true
  def handle_in(frame, {_, socket} = state) do
    if AgentBrowser.live?(socket.assigns.agent_browser),
      do: super(frame, state),
      else: stop(state)
  end

  @impl true
  def handle_info(:check_agent_browser, {_, socket} = state) do
    if AgentBrowser.live?(socket.assigns.agent_browser) do
      Process.send_after(self(), :check_agent_browser, 5000)
      {:ok, state}
    else
      stop(state)
    end
  end

  def handle_info(message, {_, socket} = state) do
    if AgentBrowser.live?(socket.assigns.agent_browser),
      do: super(message, state),
      else: stop(state)
  end

  defp stop(state), do: {:stop, {:shutdown, :disconnected}, state}
end
