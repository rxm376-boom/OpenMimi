import { EnvHttpProxyAgent, WebSocket } from "undici";

const [base, origin] = process.argv.slice(2);
const url = new URL("/socket/websocket?vsn=2.0.0&guest=", base);
url.protocol = url.protocol === "https:" ? "wss:" : "ws:";
const dispatcher = new EnvHttpProxyAgent();
const socket = new WebSocket(url, {
  dispatcher,
  headers: { Origin: origin, "User-Agent": "Mimi-Deployment/1" },
});
const timer = setTimeout(() => {
  console.error("Timed out waiting for a Phoenix heartbeat acknowledgement.");
  process.exitCode = 1;
  socket.close();
  void dispatcher.destroy();
}, 35000);
let acknowledged = false;
socket.addEventListener("open", () => socket.send(JSON.stringify([null, "1", "phoenix", "heartbeat", {}])));
socket.addEventListener("message", message => {
  const [, ref, topic, event, payload] = JSON.parse(message.data);
  if (ref === "1" && topic === "phoenix" && event === "phx_reply" && payload.status === "ok") {
    acknowledged = true;
    console.log("OK live guest WebSocket and Phoenix heartbeat", origin);
    socket.close();
  }
});
socket.addEventListener("error", event => console.error(event.error?.message || event.message));
socket.addEventListener("close", () => {
  clearTimeout(timer);
  void dispatcher.close();
  if (!acknowledged) process.exitCode = 1;
});
