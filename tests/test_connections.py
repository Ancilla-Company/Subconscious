"""Linked accounts: credential injection, grants, REST secrets, and the management tools."""
import json
from types import SimpleNamespace

import httpx
import pytest

from subconscious_engine.approval import ALLOW, NEVER_REMEMBER, ApprovalConfig, can_remember
from subconscious_engine.services import agent_access_tools, connection_tools
from subconscious_engine.services.agent_access_tools import build_schedule, restricts_connections
from subconscious_engine.services.connections import ConnectionProblem, host_allowed, normalize_hosts
from subconscious_engine.tools import web_tools

from test_api import auth, run
from test_oauth import oauth_app

NO_APPROVAL = ApprovalConfig(create=False, read=False, update=False, delete=False)


def test_host_patterns_and_validation():
    assert host_allowed("api.github.com", ["api.github.com"])
    assert host_allowed("acme.atlassian.net", ["*.atlassian.net"])
    assert not host_allowed("atlassian.net", ["*.atlassian.net"])
    assert not host_allowed("evil.com", ["api.github.com", "*.atlassian.net"])
    assert not host_allowed("api.github.com.evil.com", ["api.github.com"])
    assert normalize_hosts(["*.Atlassian.net"], "https://api.example.com/v1") == ["api.example.com", "*.atlassian.net"]
    for bad in ("127.0.0.1", "localhost", "not a host", "*", "evil"):
        with pytest.raises(ConnectionProblem):
            normalize_hosts([bad], None)


def test_credentials_are_injected_only_for_allowed_hosts_and_never_leak(tmp_path, monkeypatch):
    async def scenario():
        async with oauth_app(tmp_path) as (client, app, store):
            service = app.state.connections
            await service.create(label="Work Jira", provider="atlassian", auth_kind="bearer",
                                 api_base_url="https://acme.atlassian.net")
            # A connection without a credential cannot be used, and says how to fix it.
            with pytest.raises(ConnectionProblem, match="Settings"):
                await service.authorize("Work Jira", "/rest/api/3/myself", "GET", agent_uuid=None, restricted=False)
            secret = (await client.put("/api/v1/connections/Work Jira/secret", headers=auth(),
                                       json={"secret": "tok-123456789"}))
            assert secret.status_code == 200 and "tok-123456789" not in secret.text
            assert secret.json()["status"] == "ready"
            assert "tok-123456789" not in (await client.get("/api/v1/connections", headers=auth())).text

            seen: list[httpx.Request] = []

            def handler(request: httpx.Request) -> httpx.Response:
                seen.append(request)
                if request.url.host == "acme.atlassian.net" and request.url.path == "/hop":
                    return httpx.Response(302, headers={"location": "https://other.example.org/landing"})
                if request.url.host == "acme.atlassian.net":
                    return httpx.Response(200, json={"echo": request.headers.get("authorization")})
                return httpx.Response(200, json={"echo": request.headers.get("authorization")})

            real_client = httpx.AsyncClient

            async def allow(url):
                return httpx.URL(url)

            monkeypatch.setattr(web_tools, "check_url", allow)
            monkeypatch.setattr(web_tools.httpx, "AsyncClient",
                                lambda **kw: real_client(transport=httpx.MockTransport(handler), **kw))
            context = SimpleNamespace(connections=service, agent_uuid=None, restrict_connections=False)
            call = web_tools.web_tool_entries()[1][3](context)

            ok = await call("/rest/api/3/myself", connection="Work Jira")
            assert ok["status"] == "success" and ok["connection"] == "Work Jira"
            assert seen[-1].headers["authorization"] == "Bearer tok-123456789"
            # The server echoed the credential back: the model must see it redacted.
            assert "tok-123456789" not in json.dumps(ok) and "[redacted]" in json.dumps(ok)

            # Redirected to another host: followed, but without the credential.
            hopped = await call("/hop", connection="Work Jira")
            assert seen[-1].url.host == "other.example.org" and "authorization" not in seen[-1].headers
            assert hopped["status"] == "success"

            # A host that is not the connection's is refused before anything is sent.
            before = len(seen)
            refused = await call("https://evil.example.com/x", connection="Work Jira")
            assert refused["status"] == "error" and "may only be used with" in refused["error"]
            assert len(seen) == before
            plain_http = await call("http://acme.atlassian.net/x", connection="Work Jira")
            assert plain_http["status"] == "error" and "https" in plain_http["error"]
            assert (await call("/x", connection="Nobody"))["status"] == "error"
    run(scenario())


def test_grants_limit_an_agent_to_what_it_was_given(tmp_path):
    async def scenario():
        async with oauth_app(tmp_path) as (client, app, store):
            service = app.state.connections
            await service.create(label="Mail", auth_kind="bearer", api_base_url="https://mail.example.com")
            await service.create(label="Billing", auth_kind="bearer", api_base_url="https://billing.example.com")
            await service.set_secret("Mail", "mail-secret-1")
            await service.set_secret("Billing", "bill-secret-1")
            # Not restricted (a plain chat or a legacy agent): everything active is usable.
            assert (await service.authorize("Billing", "/v1/x", "GET", agent_uuid="a1", restricted=False)).headers
            # Restricted without a grant: refused. With a read grant: GET yes, POST no.
            with pytest.raises(ConnectionProblem, match="not granted"):
                await service.authorize("Mail", "/v1/x", "GET", agent_uuid="a1", restricted=True)
            await service.grant("a1", "Mail", "read")
            assert (await service.authorize("Mail", "/v1/x", "GET", agent_uuid="a1", restricted=True)).headers
            with pytest.raises(ConnectionProblem, match="read-only"):
                await service.authorize("Mail", "/v1/x", "POST", agent_uuid="a1", restricted=True)
            await service.grant("a1", "Mail", "write")
            assert (await service.authorize("Mail", "/v1/x", "POST", agent_uuid="a1", restricted=True)).headers
            with pytest.raises(ConnectionProblem, match="not granted"):
                await service.authorize("Mail", "/v1/x", "GET", agent_uuid="a2", restricted=True)
            with pytest.raises(ConnectionProblem, match="not granted"):
                await service.authorize("Billing", "/v1/x", "GET", agent_uuid="a1", restricted=True)
            # Disabling a connection stops every use of it; removing it removes grants and the secret.
            await service.set_enabled("Mail", False)
            with pytest.raises(ConnectionProblem, match="disabled"):
                await service.authorize("Mail", "/v1/x", "GET", agent_uuid="a1", restricted=True)
            mail_id = next(c["id"] for c in await service.list() if c["label"] == "Mail")
            assert mail_id in await store.get_connection_secret_ids()
            await service.delete("Mail")
            assert await service.grants_for_agent("a1") == []
            assert mail_id not in await store.get_connection_secret_ids()
            assert [c["label"] for c in await service.list()] == ["Billing"]
    run(scenario())


def test_connection_tools_never_take_secrets_and_force_approval(tmp_path):
    async def scenario():
        async with oauth_app(tmp_path) as (client, app, store):
            tools = {t.name: t for t in app.state.connection_tools.tools(NO_APPROVAL)}
            assert set(tools) == connection_tools.FORCED_APPROVAL | connection_tools.READ_ONLY
            assert all(tools[n].requires_approval for n in connection_tools.FORCED_APPROVAL)
            assert not any(tools[n].requires_approval for n in connection_tools.READ_ONLY)
            assert connection_tools.FORCED_APPROVAL <= NEVER_REMEMBER
            assert not any(can_remember(n) for n in connection_tools.FORCED_APPROVAL)
            parameters = {p for t in tools.values() for p in t.function_schema.json_schema.get("properties", {})}
            assert not parameters & {"secret", "password", "token", "api_key", "username"}

            # A restricted agent can only list its own grants; it cannot add or widen anything.
            restricted = {t.name for t in app.state.connection_tools.tools(
                NO_APPROVAL, agent_uuid="a1", restricted=True)}
            assert restricted == {"list_connections"}

            added = await tools["add_connection"].function(
                label="Work Jira", provider="atlassian", auth="oauth")
            assert added["ok"] is True and added["authKind"] == "oauth_mcp" and added["status"] == "needs_sign_in"
            assert "mcp.atlassian.com" in json.dumps(added["allowedHosts"])
            assert (await tools["add_connection"].function(label="Work Jira", provider="atlassian"))["ok"] is False
            assert (await tools["add_connection"].function(label="X", provider="nope"))["ok"] is False
            assert (await tools["add_connection"].function(label="Insecure", auth="oauth", mcp_url="http://x.com/mcp"))["ok"] is False
            api = await tools["add_connection"].function(
                label="GitHub", provider="github", auth="bearer")
            assert api["status"] == "needs_credential" and "Settings" in api["next"]
            assert (await tools["add_connection"].function(label="NoHost", auth="bearer"))["ok"] is False

            listed = await tools["list_connections"].function()
            assert {c["label"] for c in listed} == {"Work Jira", "GitHub"}
            assert "secret" not in json.dumps(listed).lower()
            # The OAuth connection created its MCP server; removing the connection removes it too.
            registry = (await client.get("/api/v1/tool-registry", headers=auth())).json()
            assert any(t["name"] == "Work Jira" for t in registry)
            assert (await tools["remove_connection"].function("Work Jira")) == {"ok": True, "removed": "Work Jira"}
            registry = (await client.get("/api/v1/tool-registry", headers=auth())).json()
            assert not any(t["name"] == "Work Jira" for t in registry)

            found = await tools["search_connection_providers"].function("jira", include_registries=False)
            assert [p["key"] for p in found["providers"]] == ["atlassian"]
            assert found["providers"][0]["oauthRegistration"] == "dcr"
    run(scenario())


def test_access_tools_scope_an_inbox_agent(tmp_path):
    async def scenario():
        root = tmp_path / "biz"
        (root / "policies").mkdir(parents=True)
        (root / "secrets").mkdir()
        async with oauth_app(tmp_path) as (client, app, store):
            workspace = (await client.post("/api/v1/workspaces", headers=auth(), json={
                "name": "Biz", "directories": json.dumps([str(root)])})).json()["uuid"]
            agents = {t.name: t for t in app.state.agent_tools.tools(NO_APPROVAL, workspace_uuid=workspace)}
            tools = {t.name: t for t in app.state.access_tools.tools(NO_APPROVAL, workspace_uuid=workspace)}
            assert set(tools) == agent_access_tools.FORCED_APPROVAL | agent_access_tools.READ_ONLY
            assert all(tools[n].requires_approval for n in agent_access_tools.FORCED_APPROVAL)
            assert agent_access_tools.FORCED_APPROVAL <= NEVER_REMEMBER
            assert not any(can_remember(n) for n in agent_access_tools.FORCED_APPROVAL)

            await agents["create_agent"].function(name="Inbox", instructions="Answer email.")
            await app.state.connection_tools.connections.create(
                label="Mail", auth_kind="bearer", api_base_url="https://mail.example.com")

            # Directories: an existing sub-folder works; outside the workspace or missing does not.
            ok = await tools["set_agent_directories"].function("Inbox", ["policies"])
            assert ok["ok"] is True and ok["directories"] == {"root": 0, "folders": ["policies"]}
            for bad in (["missing"], ["../outside"], [""], []):
                assert (await tools["set_agent_directories"].function("Inbox", bad))["ok"] is False
            assert (await tools["set_agent_directories"].function("Inbox", ["policies"], root=5))["ok"] is False

            # Tool groups: only the listed groups stay on, and the agent becomes connection-restricted.
            assert (await tools["set_agent_tool_groups"].function("Inbox", ["nope"]))["ok"] is False
            groups = await tools["set_agent_tool_groups"].function("Inbox", ["local"])
            assert groups["ok"] is True and groups["restrictedToGrantedConnections"] is True
            granted = await tools["grant_agent_connection"].function("Inbox", "Mail", "read")
            assert granted["ok"] is True and granted["access"] == "read"
            assert (await tools["grant_agent_connection"].function("Inbox", "Mail", "root"))["ok"] is False
            assert (await tools["grant_agent_connection"].function("Inbox", "Missing"))["ok"] is False

            # Triggers: a schedule runs the agent on its own.
            made = await tools["create_agent_trigger"].function(
                "Inbox", "Check the inbox and reply to new messages.", trigger_name="Check mail", every_minutes=15)
            assert made["ok"] is True and made["schedule"] == {"mode": "interval", "seconds": 900}
            assert made["nextRunUtc"]
            assert (await tools["create_agent_trigger"].function("Inbox", "x"))["ok"] is False  # no schedule
            assert (await tools["create_agent_trigger"].function("Inbox", "x", every_minutes=5, cron="* * * * *"))["ok"] is False
            assert (await tools["create_agent_trigger"].function("Inbox", "x", cron="not a cron"))["ok"] is False
            weekdays = await tools["create_agent_trigger"].function(
                "Inbox", "Morning summary.", trigger_name="Morning", cron="0 9 * * 1-5")
            assert weekdays["ok"] is True

            access = await tools["get_agent_access"].function("Inbox")
            assert access["directories"] == {"0": ["policies"]}
            assert access["toolGroups"] == {"local": True}
            assert access["connections"]["restrictedToGranted"] is True
            assert [(g["connection"], g["access"]) for g in access["connections"]["granted"]] == [("Mail", "read")]
            assert {t["name"] for t in access["triggers"]} == {"Check mail", "Morning"}
            assert "allow" in access["unattendedNote"]

            paused = await tools["update_agent_trigger"].function("Check mail", enabled=False)
            assert paused["ok"] is True and paused["enabled"] is False and paused["nextRunUtc"] is None
            assert (await tools["update_agent_trigger"].function("Check mail"))["ok"] is False
            assert (await tools["delete_agent_trigger"].function("Morning"))["ok"] is True
            assert len(await tools["list_agent_triggers"].function("Inbox")) == 1

            revoked = await tools["revoke_agent_connection"].function("Inbox", "Mail")
            assert revoked == {"ok": True, "agent": "Inbox", "revoked": "Mail"}
            assert (await tools["set_agent_directories"].function("Inbox", clear=True))["ok"] is True
            assert (await tools["get_agent_access"].function("Inbox"))["directories"].startswith("inherits")

            detail = await agents["get_agent"].function("Inbox")
            assert restricts_connections(json.dumps(detail["toolsConfig"])) is True
            assert (await tools["get_agent_access"].function("Nobody"))["ok"] is False
    run(scenario())


def test_build_schedule_accepts_exactly_one_style():
    assert build_schedule(15, None, None, None) == {"mode": "interval", "seconds": 900}
    assert build_schedule(None, "0 9 * * *", None, None) == {"mode": "cron", "expr": "0 9 * * *"}
    assert build_schedule(None, None, "2030-01-01T09:00:00Z", "daily")["repeat"] == "daily"
    for args in ((None, None, None, None), (5, "* * * * *", None, None), (0, None, None, None)):
        with pytest.raises(ValueError):
            build_schedule(*args)


def test_an_unattended_run_cannot_change_access_even_when_allowed():
    from subconscious_engine.services.trigger_runner import _HeadlessSession

    forced = connection_tools.FORCED_APPROVAL | agent_access_tools.FORCED_APPROVAL
    allowing = ApprovalConfig(tools={name: ALLOW for name in (*forced, "http_request", "list_connections")})

    class Call:
        def __init__(self, name):
            self.tool_name = name

    async def scenario():
        session = _HeadlessSession.__new__(_HeadlessSession)
        session._approval = allowing
        # Nobody is watching, so tools that change who can reach what are refused whatever the config says...
        for name in sorted(forced):
            assert await session._request_approval("t", "th", Call(name)) is False, name
        # ...while an API call the agent's own config allows (with its granted connection) runs.
        assert await session._request_approval("t", "th", Call("http_request")) is True
        assert await session._request_approval("t", "th", Call("fetch_url")) is False  # ask by default

    run(scenario())


def test_a_restricted_agent_only_gets_the_mcp_servers_it_was_granted(tmp_path):
    from test_configured_tools import Runtime, add_row, by_name, mcp_config

    async def scenario():
        async with Runtime(tmp_path) as (database, runtime):
            granted = await add_row(database, "Granted", "mcp", mcp_config())
            await add_row(database, "Other", "mcp", mcp_config())
            await add_row(database, "Shell", "cli", json.dumps({"command": "git"}))

            everything = by_name(await runtime.tools_for_turn(ApprovalConfig()))
            assert {"granted__echo", "other__echo", "run_shell"} <= set(everything)

            # Restricted with no grants: nothing (no MCP, no CLI, no ACP session tools).
            assert await runtime.tools_for_turn(ApprovalConfig(), only={}) == []

            # Read access: only the tools that change nothing, and only from the granted server.
            read = by_name(await runtime.tools_for_turn(ApprovalConfig(), only={granted: "read"}))
            assert set(read) == {"granted__echo"}

            # Write access: the whole server, still nothing from the others.
            write = by_name(await runtime.tools_for_turn(ApprovalConfig(), only={granted: "write"}))
            assert {"granted__echo", "granted__shout", "granted__server_info"} <= set(write)
            assert not any(name.startswith(("other__", "run_shell")) for name in write)

    run(scenario())


# --- the credential form: the secret goes to the engine, never through the model ------------------


def test_credential_request_keeps_the_secret_out_of_the_model_frames_and_listings(tmp_path):
    import asyncio

    async def scenario():
        async with oauth_app(tmp_path) as (client, app, store):
            tools = {t.name: t for t in app.state.connection_tools.tools(NO_APPROVAL)}
            assert "request_connection_credential" in tools
            assert tools["request_connection_credential"].requires_approval is True
            assert "request_connection_credential" in NEVER_REMEMBER
            # A restricted agent is never offered the form.
            assert "request_connection_credential" not in {
                t.name for t in app.state.connection_tools.tools(NO_APPROVAL, agent_uuid="a", restricted=True)}

            await tools["add_connection"].function(label="GitHub", provider="github", auth="bearer")
            await tools["add_connection"].function(label="Shop", auth="basic", api_base_url="https://shop.example.com")
            await tools["add_connection"].function(label="Hosted", provider="atlassian", auth="oauth")
            assert (await tools["request_connection_credential"].function("Hosted"))["ok"] is False  # uses sign-in
            assert (await tools["request_connection_credential"].function("Nobody"))["ok"] is False

            frames = []

            async def notify(frame_type, payload):
                frames.append((frame_type, payload))

            broker = app.state.credential_broker
            broker.attach("turn-1", notify)
            call = asyncio.ensure_future(tools["request_connection_credential"].function("GitHub"))
            for _ in range(100):
                pending = await client.get("/api/v1/credentials/pending", headers=auth())
                if pending.json():
                    break
                await asyncio.sleep(0.02)
            [item] = pending.json()
            assert item["connectionName"] == "GitHub" and item["needsUsername"] is False
            assert item["website"] == "https://github.com" and item["logoUrl"].endswith("/logo")
            assert frames[0][0] == "credential.request" and frames[0][1]["connection_name"] == "GitHub"

            # An empty value and a wrong request id are refused; the request stays open.
            url = f"/api/v1/credentials/{item['requestId']}/submit"
            assert (await client.post(url, headers=auth(), json={"secret": "  "})).status_code == 400
            assert (await client.post("/api/v1/credentials/nope/submit", headers=auth(),
                                      json={"secret": "x"})).status_code == 404
            assert (await client.post("/api/v1/credentials/pending", headers=auth())).status_code in (404, 405)

            secret = "ghp_SuperSecretToken_1234567890"
            sent = await client.post(url, headers=auth(), json={"secret": secret})
            assert sent.status_code == 200 and sent.json() == {"status": "stored"} and secret not in sent.text
            result = await asyncio.wait_for(call, 5)
            assert result["ok"] is True and result["stored"] is True and secret not in json.dumps(result)
            assert (await store.get_connection_secret(item["connectionId"]))["secret"] == secret
            # Nothing the model, the frames, the listings or the pending list can reach contains it.
            assert secret not in json.dumps(frames)
            assert [f[0] for f in frames] == ["credential.request", "credential.resolved"]
            assert secret not in (await client.get("/api/v1/connections", headers=auth())).text
            assert secret not in json.dumps(await tools["list_connections"].function())
            assert (await client.get("/api/v1/credentials/pending", headers=auth())).json() == []
            # The request is single use.
            assert (await client.post(url, headers=auth(), json={"secret": "again"})).status_code == 404

            # Basic auth needs a username; cancelling reports it and stores nothing.
            call = asyncio.ensure_future(tools["request_connection_credential"].function("Shop"))
            for _ in range(100):
                pending = (await client.get("/api/v1/credentials/pending", headers=auth())).json()
                if pending:
                    break
                await asyncio.sleep(0.02)
            assert pending[0]["needsUsername"] is True
            missing = await client.post(f"/api/v1/credentials/{pending[0]['requestId']}/submit", headers=auth(),
                                        json={"secret": "pw"})
            assert missing.status_code == 400
            assert (await client.post(f"/api/v1/credentials/{pending[0]['requestId']}/cancel",
                                      headers=auth())).status_code == 204
            cancelled = await asyncio.wait_for(call, 5)
            assert cancelled["ok"] is False and cancelled["stored"] is False and cancelled["status"] == "cancelled"
            assert (await store.get_connection_secret(pending[0]["connectionId"])) == {}

            # Stopping the turn removes the form everywhere.
            call = asyncio.ensure_future(tools["request_connection_credential"].function("Shop"))
            await asyncio.sleep(0.2)
            call.cancel()
            with pytest.raises(asyncio.CancelledError):
                await call
            assert (await client.get("/api/v1/credentials/pending", headers=auth())).json() == []
            assert frames[-1][0] == "credential.resolved" and frames[-1][1]["status"] == "cancelled"
    run(scenario())


def test_a_credential_request_expires(tmp_path):
    import asyncio
    from subconscious_engine.services.credential_requests import CredentialBroker

    async def scenario():
        now = [1000.0]
        broker = CredentialBroker(timeout=5, clock=lambda: now[0])
        pending = await broker.request(connection_uuid="c1", label="Mail", auth_kind="bearer")
        assert [p.request_id for p in await broker.list_pending()] == [pending.request_id]
        now[0] += 6
        assert await broker.list_pending() == []
        assert await broker.wait(pending) == "expired"
        with pytest.raises(KeyError):
            await broker.submit(pending.request_id, "secret", None, lambda *a: None)
    run(scenario())


# --- connections made over REST, logos ------------------------------------------------------------


def test_rest_creates_a_preset_oauth_connection_with_its_server_and_a_website(tmp_path):
    async def scenario():
        async with oauth_app(tmp_path) as (client, app, store):
            created = await client.post("/api/v1/connections", headers=auth(), json={
                "label": "Work Jira", "provider": "atlassian", "authKind": "oauth_mcp"})
            assert created.status_code == 201, created.text
            body = created.json()
            assert body["status"] == "needs_sign_in" and body["website"] == "https://www.atlassian.com"
            assert body["logoUrl"] == f"connections/{body['id']}/logo" and body["toolId"]
            assert any(t["name"] == "Work Jira"
                       for t in (await client.get("/api/v1/tool-registry", headers=auth())).json())

            # A custom API connection gets a website guessed from its API host.
            custom = (await client.post("/api/v1/connections", headers=auth(), json={
                "label": "Acme", "authKind": "bearer", "apiBaseUrl": "https://api.acme.io/v2"})).json()
            assert custom["website"] == "https://acme.io" and custom["status"] == "needs_credential"
            assert (await client.post("/api/v1/connections", headers=auth(), json={
                "label": "Bad", "authKind": "oauth_mcp", "mcpUrl": "http://x.com/mcp"})).status_code == 400
            assert (await client.post("/api/v1/connections", headers=auth(), json={
                "label": "Bad2", "authKind": "bearer", "apiBaseUrl": "https://a.example.com",
                "website": "http://insecure.example.com"})).status_code == 400
            # Sign-in is only for OAuth connections; removal also removes the MCP server.
            assert (await client.post(f"/api/v1/connections/{custom['id']}/sign-in", headers=auth())).status_code == 400
            assert (await client.delete("/api/v1/connections/Work Jira", headers=auth())).status_code == 204
            assert not any(t["name"] == "Work Jira"
                           for t in (await client.get("/api/v1/tool-registry", headers=auth())).json())
            assert (await client.delete("/api/v1/connections/Work Jira", headers=auth())).status_code == 404
    run(scenario())


def test_derive_website_strips_service_prefixes():
    from subconscious_engine.services.connections import derive_website
    assert derive_website("https://api.acme.io/v2") == "https://acme.io"
    assert derive_website("https://mcp.linear.app/mcp") == "https://linear.app"
    assert derive_website("*.atlassian.net") == "https://atlassian.net"
    assert derive_website(None, "") is None
    assert derive_website("localhost") is None


def test_logo_is_fetched_by_the_engine_cached_and_served_authenticated(tmp_path, monkeypatch):
    from subconscious_engine.services import connection_logos

    png = b"\x89PNG\r\n\x1a\n" + b"x" * 40
    seen = []

    def handler(request: httpx.Request) -> httpx.Response:
        seen.append(str(request.url))
        if request.url.path == "/":
            return httpx.Response(200, headers={"content-type": "text/html"}, text=(
                '<html><head><link rel="icon" href="/logo.svg">'
                '<link rel="icon" sizes="32x32" href="/small.png">'
                '<link rel="apple-touch-icon" sizes="180x180" href="/big.png"></head></html>'))
        if request.url.path == "/big.png":
            return httpx.Response(200, headers={"content-type": "image/png"}, content=png)
        return httpx.Response(404)

    real_client = httpx.AsyncClient

    async def allow(url):
        return httpx.URL(url)

    monkeypatch.setattr(web_tools, "check_url", allow)
    monkeypatch.setattr(connection_logos.httpx, "AsyncClient",
                        lambda **kw: real_client(**{"transport": httpx.MockTransport(handler), **kw}))

    async def scenario():
        async with oauth_app(tmp_path) as (client, app, store):
            made = (await client.post("/api/v1/connections", headers=auth(), json={
                "label": "Acme", "authKind": "bearer", "apiBaseUrl": "https://api.acme.io",
                "website": "https://acme.io"})).json()
            url = f"/api/v1/connections/{made['id']}/logo"
            assert (await client.get(url)).status_code == 401  # logos are behind the engine token
            first = await client.get(url, headers=auth())
            assert first.status_code == 200 and first.content == png
            assert first.headers["content-type"] == "image/png" and "private" in first.headers["cache-control"]
            # The apple-touch icon wins over the small icon, and the SVG was skipped.
            assert "https://acme.io/big.png" in seen and "https://acme.io/logo.svg" not in seen
            fetches = len(seen)
            assert (await client.get(url, headers=auth())).content == png and len(seen) == fetches  # cached

            # No website, or a site without an icon: 404 so the client shows its placeholder.
            plain = (await client.post("/api/v1/connections", headers=auth(), json={"label": "Plain"})).json()
            assert plain["logoUrl"] is None
            assert (await client.get(f"/api/v1/connections/{plain['id']}/logo", headers=auth())).status_code == 404
    run(scenario())


# --- filesystem tools honour the agent's folder scope ---------------------------------------------


def test_filesystem_tools_are_confined_to_the_agents_folders(tmp_path):
    from subconscious_engine.rag.scope import WorkspaceAccessScope
    from subconscious_engine.tools.filesystem_tools import filesystem_tool_entries

    async def scenario():
        root = tmp_path / "biz"
        (root / "policies" / "sub").mkdir(parents=True)
        (root / "secrets").mkdir()
        (root / "policies" / "faq.txt").write_text("answers", encoding="utf-8")
        (root / "policies" / "sub" / "deep.txt").write_text("deep", encoding="utf-8")
        (root / "secrets" / "keys.txt").write_text("hunter2", encoding="utf-8")
        (tmp_path / "outside.txt").write_text("outside", encoding="utf-8")
        async with oauth_app(tmp_path) as (client, app, store):
            workspace = (await client.post("/api/v1/workspaces", headers=auth(), json={
                "name": "Biz", "directories": json.dumps([str(root)])})).json()["uuid"]

            def tools_for(scope):
                context = SimpleNamespace(scope=scope, database=app.state.database, workspace_uuid=workspace)
                return {name: factory(context) for _, name, _, factory in filesystem_tool_entries()}

            limited = tools_for(WorkspaceAccessScope.of({0: ["policies"]}))
            read = limited["read_filesystem_file"]
            # Inside: absolute, or relative to the first workspace folder.
            assert (await read(str(root / "policies" / "faq.txt")))["content"] == "answers"
            assert (await read("policies/sub/deep.txt"))["content"] == "deep"
            # Outside: siblings, the workspace itself, traversal and absolute paths elsewhere.
            for bad in ("secrets/keys.txt", str(root / "secrets" / "keys.txt"), "policies/../secrets/keys.txt",
                        str(tmp_path / "outside.txt"), "../outside.txt", "policies/../../outside.txt", "."):
                with pytest.raises(PermissionError, match="outside the folders"):
                    await read(bad)
            with pytest.raises(PermissionError):
                await limited["write_filesystem_file"]("secrets/new.txt", "x")
            with pytest.raises(PermissionError):
                await limited["delete_filesystem_path"]("secrets/keys.txt")
            with pytest.raises(PermissionError):  # a move may not leave the folder either
                await limited["move_filesystem_path"]("policies/faq.txt", "secrets/faq.txt")
            assert not (root / "secrets" / "faq.txt").exists() and (root / "secrets" / "keys.txt").exists()
            assert (await limited["write_filesystem_file"]("policies/new.txt", "ok"))["status"] == "written"
            assert (await limited["copy_filesystem_path"]("policies/faq.txt", "policies/copy.txt"))["status"] == "copied"

            # Listing: the folder itself, and the workspace root shows only the way down.
            inside = await limited["list_filesystem_directory"]("policies")
            assert {e["name"] for e in inside["entries"]} >= {"faq.txt", "sub"}
            above = await limited["list_filesystem_directory"](str(root))
            assert [e["name"] for e in above["entries"]] == ["policies"]
            with pytest.raises(PermissionError):
                await limited["list_filesystem_directory"]("secrets")
            with pytest.raises(PermissionError):
                await limited["list_filesystem_directory"](str(tmp_path))

            # A link inside the folder cannot lead out of it.
            link = root / "policies" / "escape"
            try:
                link.symlink_to(root / "secrets", target_is_directory=True)
            except (OSError, NotImplementedError):
                pass  # symlinks need a privilege on some Windows setups
            else:
                with pytest.raises(PermissionError):
                    await read("policies/escape/keys.txt")

            # Without a scope nothing changes (any path, as before); a denied scope reaches nothing.
            free = tools_for(WorkspaceAccessScope.unrestricted())
            assert (await free["read_filesystem_file"](str(tmp_path / "outside.txt")))["content"] == "outside"
            nothing = tools_for(WorkspaceAccessScope.denied())
            with pytest.raises(PermissionError):
                await nothing["read_filesystem_file"]("policies/faq.txt")
    run(scenario())
