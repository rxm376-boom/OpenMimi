function app(env) {
  // The public site, channels and background jobs share the same Phoenix VM.
  return env.MIMI.get(env.MIMI.idFromName("production"));
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.protocol === "http:") {
      url.protocol = "https:";
      return Response.redirect(url, 308);
    }
    const headers = new Headers(request.headers);
    headers.set("X-Forwarded-Proto", "https");
    headers.set("X-Forwarded-Host", url.host);
    headers.delete("X-Forwarded-For");
    const ip = request.headers.get("CF-Connecting-IP");
    if (ip) headers.set("X-Forwarded-For", ip);
    return app(env).fetch(new Request(request, { headers }));
  },

  async scheduled(_event, env) {
    // Wake a stopped instance after a platform restart and keep Oban processing during quiet hours.
    const response = await app(env).fetch(new Request(new URL("/api/v1/health/ready", env.BACKEND_URL), {
      headers: { "X-Forwarded-Proto": "https" },
    }));
    await response.text();
    if (!response.ok) throw new Error("Mimi database readiness check failed");
  },
};
