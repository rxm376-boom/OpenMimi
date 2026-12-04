import assert from "node:assert/strict";
import test from "node:test";
import edge from "./edge.js";

test("web and cron use the same instance; only the edge supplies the rate-limit address", async () => {
  const calls = [];
  const stub = { fetch: async request => { calls.push(request); return new Response("ready"); } };
  const env = { BACKEND_URL: "https://api.mimi.example", MIMI: {
    idFromName: name => { assert.equal(name, "production"); return name; },
    get: () => stub,
  }};
  const url = "https://api.mimi.example/api/v1/health/ready";
  const request = new Request(url, { headers: {
    "CF-Connecting-IP": "192.0.2.17", "X-Forwarded-For": "untrusted", "X-Forwarded-Proto": "http",
  }});
  assert.equal((await edge.fetch(request, env)).status, 200);
  await edge.scheduled({}, env);
  assert.equal(calls.length, 2);
  assert.equal(calls[0].headers.get("x-forwarded-for"), "192.0.2.17");
  assert.equal(calls[0].headers.get("x-forwarded-host"), "api.mimi.example");
  for (const call of calls) {
    assert.equal(call.url, url);
    assert.equal(call.headers.get("x-forwarded-proto"), "https");
  }
  const redirect = await edge.fetch(new Request("http://mimi.example/e/example"), env);
  assert.equal(redirect.status, 308);
  assert.equal(redirect.headers.get("location"), "https://mimi.example/e/example");
  assert.equal(calls.length, 2);
});
