"""Exercise a disposable local Mimi instance with Chromium and the official MCP SDK.

Install checks/requirements.txt, the Node SDK in checks, and Chromium on PATH.
The test creates two accounts and an event in the configured disposable instance.
Set MIMI_TEST_NATIVE_UI=1 to also create a native-only account and a blank event.
"""
import asyncio
import base64
import hashlib
import json
import os
import re
import secrets
import shutil
from pathlib import Path
from contextlib import asynccontextmanager
from urllib.parse import parse_qs, urlencode, urlsplit

import httpx
from mcp import ClientSession
from mcp.client.streamable_http import streamablehttp_client
from playwright.async_api import async_playwright

BASE = os.environ.get("MIMI_TEST_ORIGIN", "http://localhost:4000").rstrip("/")
CALLBACK = "http://127.0.0.1:41862/mimi-test/callback"


def nonce():
    return secrets.token_urlsafe(32)


async def register_account(api):
    email = f"journey-{secrets.token_hex(10)}@example.com"
    password = nonce()
    account = await api.post("/api/v1/auth/register", json={"email": email, "password": password})
    account.raise_for_status()
    return email, password


async def connect(browser, api, server, registration, account, scope=None):
    client_id = registration["client_id"]
    email, password = account
    verifier = nonce()
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
    state = nonce()
    query = {"response_type": "code", "client_id": client_id, "redirect_uri": CALLBACK,
             "code_challenge": challenge, "code_challenge_method": "S256",
             "resource": BASE + "/mcp", "state": state}
    if scope is not None:
        query["scope"] = scope
    page = await browser.new_page()
    try:
        await page.route(CALLBACK + "*", lambda route: route.fulfill(status=200, body="Connected"))
        await page.goto(server["authorization_endpoint"] + "?" + urlencode(query), timeout=90000)
        await page.get_by_label("Email", exact=True).fill(email)
        await page.get_by_label("Password", exact=True).fill(password)
        await page.get_by_role("button", name="Sign in", exact=True).click()
        await page.locator('button[name="decision"][value="allow"]').click(timeout=30000)
        await page.wait_for_url(CALLBACK + "*")
        returned = parse_qs(urlsplit(page.url).query)
        assert returned["state"] == [state]
        assert returned["iss"] == [server["issuer"]]
    finally:
        await page.close()
    exchanged = await api.post(server["token_endpoint"], data={
        "grant_type": "authorization_code", "client_id": client_id, "redirect_uri": CALLBACK,
        "resource": BASE + "/mcp", "code_verifier": verifier, "code": returned["code"][0]})
    exchanged.raise_for_status()
    grant = exchanged.json()
    expected = registration["scope"] if scope is None else scope
    assert set(grant["scope"].split()) == set(expected.split()), "OAuth granted unexpected permissions"
    return grant["access_token"]


@asynccontextmanager
async def session(token, usage=None):
    async with streamablehttp_client(BASE + "/mcp", headers={"Authorization": "Bearer " + token}) as streams:
        async with ClientSession(streams[0], streams[1]) as client:
            initialized = await client.initialize()
            if usage is not None:
                usage["instructions"] = initialized.instructions
            yield client


async def tool(client, name, args, usage=None):
    result = await client.call_tool(name, args)
    assert not result.isError, (name, result.structuredContent)
    if usage is not None:
        usage["responses"].extend(block.text for block in result.content if block.type == "text")
        usage["requests"].append(json.dumps({"name": name, "arguments": args}, separators=(",", ":")))
        usage["wire"].append(result.model_dump_json(by_alias=True, exclude_none=True))
    return result.structuredContent


async def venue_action(host, event_id, kind, label=None):
    args = {"event_id": event_id, "limit": 50}
    while True:
        page = await tool(host, "list_interactions", args)
        for action in page["interactions"]:
            if action["kind"] == kind and (label is None or action["label"] == label):
                return action["interaction_id"]
        if page["next_cursor"] is None:
            raise AssertionError(f"The host's agent could not discover {kind} for this event.")
        args["cursor"] = page["next_cursor"]


async def lock_venue(host, event_id, venue):
    ref = {"event_id": event_id}
    assert (await tool(host, "get_event", ref))["role"] == "owner"
    change = {"op": "group_picks", "place": True}
    preview = await tool(host, "preview_event_setting", {**ref, "change": change})
    saved = await tool(host, "apply_event_setting", {
        **ref, "preview": preview["preview"], "idempotency_key": nonce()
    })
    assert saved["applied"]
    suggest = await venue_action(host, event_id, "place_suggest")
    await tool(host, "perform_interaction", {
        **ref, "interaction_id": suggest, "input": {"name": venue}, "idempotency_key": nonce()
    })
    lock = await venue_action(host, event_id, "place_lock", f"Set {venue} as the event venue")
    request = {**ref, "interaction_id": lock, "input": {"confirm": True}, "idempotency_key": nonce()}
    receipt = await tool(host, "perform_interaction", request)
    assert receipt["outcome"] == "accepted"
    assert await tool(host, "perform_interaction", request) == receipt


async def open_flutter(page, url):
    await page.goto(url, wait_until="domcontentloaded")
    await page.locator("flutter-view").wait_for(state="attached", timeout=60000)
    placeholder = page.locator("flt-semantics-placeholder")
    await placeholder.evaluate_all("(elements) => elements[0]?.click()")


async def check_mixed_paths(browser, api, host, guest_token, event_id, event_url):
    """A person with no MCP grant creates a blank page and edits an agent-created page."""
    human = await register_account(api)
    origin = urlsplit(event_url)
    web = f"{origin.scheme}://{origin.netloc}"
    page = await browser.new_page(viewport={"width": 1440, "height": 1000})
    page.set_default_timeout(35000)

    def button(name):
        return page.get_by_role("button", name=name, exact=True)

    try:
        await open_flutter(page, web)
        await button("Sign in").click()
        await button("Use a password instead").click()
        await page.get_by_role("textbox", name=re.compile("Email", re.I)).fill(human[0])
        await page.get_by_role("textbox", name="Password", exact=True).click()
        await page.keyboard.type(human[1])
        await button("Sign in").click()
        await button("Dismiss").click()
        await button("Create event").click()
        await button("Build it").wait_for()
        await button("Start a blank event").click()
        await page.get_by_role("textbox", name=re.compile("Event name")).fill("A handmade event")
        await button("Create event").click()
        await page.get_by_role("banner", name=re.compile("A handmade event")).wait_for()

        await open_flutter(page, event_url)
        await button("Maybe").first.click()
        await page.get_by_role("textbox", name=re.compile("Your name")).fill("Visual co-host")
        await button("Save").click()
        await page.get_by_role("banner").wait_for()
        event = {"event_id": event_id}

        async def roster():
            return (await tool(host, "list_event_people", {**event, "view": "roster"}))["members"]

        async with asyncio.timeout(20):
            while True:
                members = await roster()
                person = next((m for m in members if m.get("signature_name") == "Visual co-host"
                               and m.get("rsvp") == "maybe"), None)
                if person:
                    break
                await asyncio.sleep(0.25)
        await tool(host, "manage_event_people", {
            **event, "change": {"op": "set_cohost", "person": person["person"], "on": True},
            "idempotency_key": nonce()
        })
        frozen = await tool(host, "create_draft", {**event, "idempotency_key": nonce()})

        await open_flutter(page, event_url)
        await button("Make it yours").first.click()
        await button("Name Saturday supper").click()
        new_title = "Neighborhood dinner by co-host"
        name_field = page.get_by_role("textbox", name="What everyone will see it called", exact=True)
        await name_field.click()
        await name_field.press("ControlOrMeta+a")
        await page.keyboard.type(new_title)
        assert await name_field.input_value() == new_title
        name_editor = name_field.locator("xpath=ancestor::*[@role='group'][1]")
        await name_editor.get_by_role("button", name="Save", exact=True).click()
        await button("Name " + new_title).wait_for()
        await page.get_by_role("button", name=re.compile(r"^Design(?:,|$)")).first.click()
        await button("Text").first.click()
        await button("Heading").click()
        await page.get_by_role("heading", name="New heading", exact=True).first.wait_for()
        assert not await page.get_by_role("button", name=re.compile("Edit page definition")).count()
        assert not await page.get_by_role("button", name=re.compile("Continue with your agent")).count()
        assert (await tool(host, "get_event", event))["facts"]["title"] == "Saturday supper"
        await button("Save").last.click()

        async with asyncio.timeout(20):
            while (await tool(host, "get_event", event))["facts"]["title"] != new_title:
                await asyncio.sleep(0.25)
        stale = await host.call_tool("publish_draft", {
            "draft_id": frozen["draft_id"], "base_revision": frozen["revision"], "idempotency_key": nonce()
        })
        assert stale.isError and stale.structuredContent["code"] == "event_changed", stale.structuredContent
        fresh = await tool(host, "create_draft", {**event, "idempotency_key": nonce()})
        document = await tool(host, "get_draft", {
            "draft_id": fresh["draft_id"], "view": "document", "surface": "internal"
        })
        assert "New heading" in json.dumps(document["document"]["screens"])
        async with session(guest_token) as guest:
            guest_view = await tool(guest, "get_event", {"event_url": event_url})
            assert guest_view["facts"]["title"] == new_title
            assert guest_view["my_rsvp"]["status"] == "going"

        await page.get_by_role("button", name=re.compile("^Mimi's Desk")).first.click()
        await button("Open the whole desk").click()
        await page.get_by_role("button", name="Autopilot", exact=True).wait_for()
        await page.get_by_role("textbox").wait_for()
        assert "Ask anything, change the page, or set something to run by itself" in await page.locator("body").aria_snapshot()
        print("Passed no-agent blank creation, visual co-host changes, stale publish protection, "
              "preserved guest RSVP and Mimi's original full Desk.")
    finally:
        await page.close()


async def check_companion(browser, host, event_id):
    """A delegated browser must reach the same host event and be able to disconnect."""
    opened = await tool(host, "open_mimi_app", {"event_id": event_id})
    page = await browser.new_page()
    joined = asyncio.Event()

    def on_socket(socket):
        if urlsplit(socket.url).path != "/agent-socket/websocket":
            return

        def on_frame(frame):
            message = json.loads(frame)
            if (isinstance(message, list) and len(message) == 5
                    and message[2] == f"build:{event_id}" and message[3] == "phx_reply"
                    and message[4].get("status") == "ok"):
                joined.set()

        socket.on("framereceived", on_frame)

    page.on("websocket", on_socket)
    try:
        await open_flutter(page, opened["url"])
        end = page.get_by_role("button", name="End session", exact=True)
        await end.wait_for(timeout=45000)
        assert urlsplit(page.url).path == "/agent/session" and not urlsplit(page.url).fragment
        await asyncio.wait_for(joined.wait(), timeout=45)
        async with page.expect_response(lambda r: r.request.method == "DELETE"
                                        and urlsplit(r.url).path.endswith("/auth/agent-session")) as revoked:
            await end.click()
        assert (await revoked.value).status == 204
        await page.get_by_text("This companion session has ended.", exact=False).first.wait_for()
        print("Passed authenticated Flutter event join and delegated browser logout.")
    finally:
        await page.close()


async def main():
    async with httpx.AsyncClient(base_url=BASE, trust_env=False, timeout=90) as api, async_playwright() as pw:
        protected = (await api.get("/.well-known/oauth-protected-resource/mcp")).raise_for_status().json()
        assert protected["resource"] == BASE + "/mcp"
        server = (await api.get("/.well-known/oauth-authorization-server")).raise_for_status().json()
        registration = (await api.post(server["registration_endpoint"], json={
            "client_name": "Mimi local conformance test", "redirect_uris": [CALLBACK],
            "token_endpoint_auth_method": "none"})).raise_for_status().json()
        browser = await pw.chromium.launch(executable_path=shutil.which("chromium"), args=["--no-sandbox"])
        try:
            host_account = await register_account(api)
            guest_account = await register_account(api)
            host_token = await connect(browser, api, server, registration, host_account,
                                       "events:read events:create events:write events:publish events:share")
            guest_token = await connect(browser, api, server, registration, guest_account,
                                        "events:read events:participate")
            usage = {"requests": [], "responses": [], "wire": []}
            async with session(host_token, usage) as host:
                catalog = await host.list_tools()
                assert "publish_draft" in {entry.name for entry in catalog.tools}
                usage["tools"] = [entry.model_dump(by_alias=True, exclude_none=True) for entry in catalog.tools]
                guide = await host.read_resource("mimi://reference/v1/guide/orientation")
                usage["responses"].append(guide.contents[0].text)

                async def call(name, arguments):
                    return await tool(host, name, arguments, usage)

                await call("list_templates", {"query": "potluck", "limit": 4})
                starter = await call("get_reference", {"id": "template:potluck"})
                draft = await call("create_draft", {
                    "title": "Community supper", "template_slug": starter["clone"]["arguments"]["template_slug"],
                    "idempotency_key": nonce()
                })
                draft_id = draft["draft_id"]
                outline = (await call("get_draft", {"draft_id": draft_id}))["outline"]
                anchor = next(block["nid"] for block in outline["blocks"]
                              if block["screen"] == outline["initial_screen"] and block["path"] and isinstance(block["path"][-1], int))
                await call("search_reference", {"query": "sign up for a shift", "limit": 3})
                recipe = await call("get_reference", {"id": "recipe:signup_slots"})
                assert "choices" in recipe["inputs"]["properties"]
                edited = await call("edit_draft", {
                    "draft_id": draft_id, "base_revision": draft["revision"], "idempotency_key": nonce(),
                    "operations": [{"op": "set_title", "title": "Saturday supper"},
                                   {"op": "insert_recipe", "recipe": "signup_slots", "anchor_nid": anchor,
                                    "inputs": {"choices": [{"id": "setup", "label": "Set the table"}]}}]
                })
                board, = edited["insertions"]
                assert board["present"] and board["recipe"] == "signup_slots"
                await call("validate_draft", {"draft_id": draft_id})
                preview = await call("preview_draft", {"draft_id": draft_id, "revision": edited["revision"]})
                assert urlsplit(preview["preview_url"]).scheme in {"http", "https"}
                published = await call("publish_draft", {
                    "draft_id": draft_id, "base_revision": edited["revision"], "idempotency_key": nonce()
                })
                event_id = published["event_id"]
                assert published["visibility"] == "private"
                budget = await asyncio.create_subprocess_exec(
                    "node", str(Path(__file__).with_name("context_budget.mjs")), stdin=asyncio.subprocess.PIPE)
                await budget.communicate(json.dumps(usage).encode())
                assert budget.returncode == 0, "Authoring context exceeded the budget"
                people = await tool(host, "discover_tools", {"task": "people"})
                assert any(row["name"] == "set_event_access" for row in people["tools"])
                shared = await tool(host, "use_tool", {"name": "set_event_access", "arguments": {
                    "event_id": event_id, "visibility": "link", "idempotency_key": nonce()}})
            # The same host now consents to the client's default grant. The
            # measured authoring session above deliberately uses fewer scopes.
            host_full_token = await connect(browser, api, server, registration, host_account)
            venue = "Willow Community Hall"
            async with session(host_full_token) as host:
                await lock_venue(host, event_id, venue)
                catalog = await tool(host, "list_native_operations", {"channel": "account", "search": "save_place"})
                assert any(row["operation"] == "save_place" for row in catalog["operations"])
                save_place = {
                    "channel": "account", "idempotency_key": nonce(),
                    "steps": [{"operation": "save_place", "arguments": {"place": {"name": venue}}},
                              {"operation": "list_places"}],
                }
                saved = await tool(host, "run_native_operation", save_place)
                assert all(step["status"] == "ok" for step in saved["steps"])
                assert any(place["name"] == venue for place in saved["steps"][1]["result"]["places"])
                replay = await tool(host, "run_native_operation", save_place)
                assert replay["replayed"] and replay["receipt_id"] == saved["receipt_id"]
                if os.environ.get("MIMI_TEST_COMPANION") == "1":
                    await check_companion(browser, host, event_id)

            guest = await asyncio.create_subprocess_exec(
                "node", str(Path(__file__).with_name("guest_journey.mjs")),
                stdin=asyncio.subprocess.PIPE)
            await guest.communicate(json.dumps({
                "endpoint": BASE + "/mcp", "accessToken": guest_token, "eventUrl": shared["url"],
                "expectedVenue": venue
            }).encode())
            assert guest.returncode == 0, "The TypeScript SDK guest journey failed"
            if os.environ.get("MIMI_TEST_NATIVE_UI") == "1":
                async with session(host_full_token) as host:
                    await check_mixed_paths(browser, api, host, guest_token, event_id, shared["url"])
            print("Passed OAuth consent for two people. The host's Python agent published the event "
                  "and locked its venue. The guest's TypeScript agent saw the venue, RSVPed, "
                  "claimed a shift and verified durable replay.")
        finally:
            await browser.close()


if __name__ == "__main__":
    asyncio.run(main())
