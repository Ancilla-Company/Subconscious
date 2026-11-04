"""Off / Ask / Allow policies, remembered "always allow", the approval protocol and revocation."""

from __future__ import annotations

import asyncio
import json
import re
from types import SimpleNamespace

import pytest
from sqlalchemy import select

from subconscious_engine import approval as approval_module
from subconscious_engine.api import websocket as websocket_module
from subconscious_engine.api.websocket import WebSocketSession
from subconscious_engine.approval import (
    ALLOW,
    ASK,
    NEVER_REMEMBER,
    OFF,
    ApprovalConfig,
    can_remember,
)
from subconscious_engine.services import agent_tools, tool_management
from subconscious_engine.storage.models import ConversationThread, Workspace
from test_api import api_client, auth
from test_client_tools import PeerSocket, payload, tool
from test_configured_tools import TurnSocket, turn_fixture


def run(coro):
    return asyncio.run(coro)


# --- the policy model ---------------------------------------------------------------------------------


def test_old_booleans_mean_ask_and_allow_and_round_trip_unchanged():
    config = ApprovalConfig.from_json('{"create": true, "read": false, "update": true, "delete": false}')
    assert (config.create, config.read, config.update, config.delete) == (ASK, ALLOW, ASK, ALLOW)
    assert config.to_dict() == {"create": True, "read": False, "update": True, "delete": False}
    assert json.loads(config.to_json()) == config.to_dict()


def test_strings_and_off_are_read_and_written_as_strings():
    config = ApprovalConfig.from_json('{"read": "allow", "update": "off", "delete": "ask"}')
    assert (config.read, config.update, config.delete, config.create) == (ALLOW, OFF, ASK, ASK)
    assert config.to_dict() == {"create": "ask", "read": "allow", "update": "off", "delete": "ask"}


@pytest.mark.parametrize("value", ["sometimes", "", 0, 1, None, [], {}, "OFFF"])
def test_a_value_the_engine_does_not_understand_asks(value):
    assert ApprovalConfig.from_json(json.dumps({"read": value})).read == ASK


def test_policy_names_ignore_case_and_whitespace():
    assert ApprovalConfig.from_json('{"read": " Allow ", "update": "OFF"}').read == ALLOW
    assert ApprovalConfig.from_json('{"read": " Allow ", "update": "OFF"}').update == OFF


def test_legacy_query_and_mutation_still_apply_and_explicit_keys_win():
    config = ApprovalConfig.from_json('{"query": false, "mutation": false, "delete": true}')
    assert (config.read, config.create, config.update, config.delete) == (ALLOW, ALLOW, ALLOW, ASK)


def test_per_tool_overrides_beat_the_operation_class():
    config = ApprovalConfig.from_json(json.dumps({
        "update": "ask", "tools": {"write_file": "allow", "run_command": "off", "read_file": "ask"},
        "read": "allow"}))
    assert config.policy_for("write_file") == ALLOW  # class says ask
    assert config.policy_for("run_command") == OFF
    assert config.policy_for("read_file") == ASK  # class says allow
    assert config.policy_for("replace_in_file") == ASK
    assert config.requires("write_file") is False
    assert config.requires("read_file") is True


def test_a_platform_read_tool_is_allowed_unless_named_explicitly():
    strict = ApprovalConfig(read=OFF)
    assert strict.policy_for("calculate") == ALLOW  # the read policy does not touch platform reads
    assert strict.policy_for("read_filesystem_file") == OFF
    named = ApprovalConfig(tools={"calculate": OFF})
    assert named.is_off("calculate")


def test_requires_fails_closed_for_a_tool_that_is_off_but_present():
    config = ApprovalConfig(update=OFF)
    assert config.is_off("run_command") and config.requires("run_command") is True
    assert config.requires_operation("update") is True
    assert config.requires_operation("bogus") is True


def test_invalid_tool_entries_ask_and_oversized_ones_are_dropped():
    config = ApprovalConfig.from_json(json.dumps({"tools": {
        "ok": "allow", "weird": "maybe", "": "allow", "x" * 201: "allow"}}))
    assert dict(config.tools) == {"ok": ALLOW, "weird": ASK}
    flood = {f"tool_{i}": "allow" for i in range(2000)}
    assert len(ApprovalConfig.from_json(json.dumps({"tools": flood})).tools) <= approval_module.MAX_TOOL_POLICIES


def test_scopes_merge_key_by_key_and_a_broken_scope_is_ignored():
    workspace = {"read": "allow", "update": "ask", "tools": {"a": "allow", "b": "allow"}}
    thread = {"update": "off", "tools": {"b": "ask"}}
    merged = ApprovalConfig.merged(json.dumps(workspace), json.dumps(thread))
    assert (merged.read, merged.update, merged.create) == (ALLOW, OFF, ASK)  # the thread did not set read
    assert dict(merged.tools) == {"a": ALLOW, "b": ASK}
    assert ApprovalConfig.merged(json.dumps(workspace), "not json") == ApprovalConfig.merged(workspace)
    assert ApprovalConfig.merged(None, "", "[]") == ApprovalConfig()
    assert ApprovalConfig.merged(workspace, None).read == ALLOW


def test_remembered_lists_only_allowed_tools_and_changes_are_immutable():
    config = ApprovalConfig(tools={"a": ALLOW, "b": ASK, "c": OFF})
    assert config.remembered() == {"a": ALLOW}
    added = config.with_tool("d", ALLOW)
    assert "d" in added.remembered() and "d" not in config.remembered()
    assert "a" not in config.without_tool("a").remembered()
    with pytest.raises(AttributeError):
        config.read = ALLOW  # type: ignore[misc]


def test_a_name_override_cannot_relax_a_tool_that_forces_approval():
    from pydantic_ai import Tool

    def make(name, forced):
        async def run() -> str:
            return "ok"

        return Tool(run, name=name, requires_approval=forced)

    # A workspace file edited by hand (or a bad client) tries to allow every dangerous tool.
    config = ApprovalConfig(update=ALLOW, tools={name: ALLOW for name in NEVER_REMEMBER})
    forced = [make(name, True) for name in sorted(NEVER_REMEMBER)]
    normal = make("write_file", True)
    kept = config.apply_to([*forced, normal])
    assert {tool.name for tool in kept} == {*NEVER_REMEMBER, "write_file"}
    assert all(tool.requires_approval is True for tool in kept if tool.name in NEVER_REMEMBER)
    # An ordinary tool named Allow stops asking, and one named Ask starts asking.
    relaxed = ApprovalConfig(tools={"write_file": ALLOW}).apply_to([make("write_file", True)])
    assert relaxed[0].requires_approval is False
    stricter = ApprovalConfig(update=ALLOW, tools={"write_file": ASK}).apply_to([make("write_file", False)])
    assert stricter[0].requires_approval is True
    # Asking can always be forced, even for a tool that never remembers.
    asked = ApprovalConfig(tools={"create_agent": ASK}).apply_to([make("create_agent", False)])
    assert asked[0].requires_approval is True


def test_tools_that_force_approval_can_never_be_remembered():
    # NEVER_REMEMBER must cover every set the tool builders use to force approval.
    assert tool_management.FORCED_APPROVAL <= NEVER_REMEMBER
    assert agent_tools.FORCED_APPROVAL <= NEVER_REMEMBER
    from subconscious_engine.services import agent_graph_tools
    assert agent_graph_tools.FORCED_APPROVAL <= NEVER_REMEMBER
    ui = set(re.findall(r'"(\w+_ui_\w+|navigate_ui|open_ui_workspace_file|set_workspace_builtin_tool_enabled)"',
                        open(websocket_module.__file__, encoding="utf-8").read()))
    assert {"set_ui_theme_color", "navigate_ui"} <= ui <= NEVER_REMEMBER
    for name in ("create_agent", "add_mcp_server", "navigate_ui"):
        assert can_remember(name) is False
        assert can_remember(f"peer__{name}") is False  # a remote copy is just as risky
    assert can_remember("write_file") is True and can_remember("peer__write_file") is True


# --- a real turn: Off removes the tool, scopes merge ---------------------------------------------------


async def start(tmp_path, *, workspace=None, thread=None):
    database, app, agent = await turn_fixture(tmp_path)
    async with database.session() as session:
        row = await session.scalar(select(Workspace).where(Workspace.uuid == "ws"))
        if workspace is not None:
            row.approval_config = json.dumps(workspace)
        if thread is not None:
            session.add(ConversationThread(uuid="th", workspace_id=row.id, title="t",
                                           approval_config=json.dumps(thread)))
        await session.commit()
    session = WebSocketSession(TurnSocket(app))
    session.client_name = "Chrome"
    return database, app, agent, session


async def turn(session, agent, **data):
    data = {"content": "hi", "workspace_uuid": "ws", **data}
    outcome = await session._run_turn("turn-1", data)
    assert outcome == ("done", None), session.socket.sent
    return {t.name: t for t in agent.tools}


def test_off_removes_tools_of_every_kind_before_the_model_sees_them(tmp_path):
    async def scenario():
        database, app, agent, session = await start(tmp_path, workspace={
            "read": "allow", "update": "allow",
            "tools": {"run_py": "off", "browser__click": "off", "read_skill": "off"}})
        try:
            await session._handle({"type": "tool.register", "data": payload(
                tool("click", operation="execute"), tool("read_page", operation="read"))})
            names = await turn(session, agent)
            assert "run_py" not in names  # a configured CLI tool
            assert "browser__click" not in names  # a client tool
            assert "browser__read_page" in names
            assert "read_filesystem_file" in names  # a built-in that was not turned off
        finally:
            await app.state.configured_tools.close()
            await database.close()

    run(scenario())


def test_an_operation_set_to_off_removes_those_tools_but_not_platform_reads(tmp_path):
    async def scenario():
        database, app, agent, session = await start(tmp_path, workspace={"update": "off", "read": "off"})
        try:
            names = await turn(session, agent)
            assert "run_py" not in names  # an update-class tool
            assert "write_filesystem_file" not in names and "read_filesystem_file" not in names
            assert "calculate" in names  # platform reads are never switched off by the class
        finally:
            await app.state.configured_tools.close()
            await database.close()

    run(scenario())


def test_the_thread_changes_only_what_it_sets(tmp_path):
    async def scenario():
        database, app, agent, session = await start(
            tmp_path,
            workspace={"read": "allow", "update": "allow"},
            thread={"tools": {"run_py": "ask"}})
        try:
            names = await turn(session, agent, thread_uuid="th", workspace_uuid=None)
            assert names["run_py"].requires_approval is True  # the thread override
            assert names["read_filesystem_file"].requires_approval is False  # the workspace's read policy
            assert names["write_filesystem_file"].requires_approval is False  # not replaced by the thread
        finally:
            await app.state.configured_tools.close()
            await database.close()

    run(scenario())


def test_off_does_not_remove_the_always_present_ui_tools(tmp_path):
    async def scenario():
        database, app, agent, session = await start(tmp_path, workspace={"update": "off"})
        try:
            await session._handle({"type": "tool.register", "data": {"tools": [{"id": "navigate_ui"}]}})
            names = await turn(session, agent)
            assert names["navigate_ui"].requires_approval is True
        finally:
            await app.state.configured_tools.close()
            await database.close()

    run(scenario())


# --- the approval protocol -----------------------------------------------------------------------------


class Call:
    def __init__(self, name):
        self.tool_name = name

    def args_as_dict(self):
        return {"path": "x"}


async def ask(session, name, decision, *, thread="th", **extra):
    waiting = asyncio.create_task(session._request_approval("turn-1", thread, Call(name)))
    await asyncio.sleep(0)
    frame = [f for f in session.socket.sent if f["type"] == "tool.approval.request"][-1]
    await session._approval("turn-1", {"approval_id": frame["data"]["approval_id"],
                                      "decision": decision, **extra})
    return await waiting, frame["data"]


@pytest.mark.parametrize(("decision", "expected"), [
    ("approve", True), ("approve_always", True), ("APPROVE", True), ("Approve_Always", True),
    ("deny", False), ("reject", False), ("always", False), ("", False), ("approved", False),
])
def test_only_the_two_approve_answers_approve(tmp_path, decision, expected):
    async def scenario():
        database, app, agent, session = await start(tmp_path, thread={})
        try:
            approved, _ = await ask(session, "write_file", decision)
            assert approved is expected
        finally:
            await app.state.configured_tools.close()
            await database.close()

    run(scenario())


def test_the_request_says_whether_the_tool_can_be_remembered(tmp_path):
    async def scenario():
        database, app, agent, session = await start(tmp_path, thread={})
        try:
            _, normal = await ask(session, "write_file", "approve")
            _, forced = await ask(session, "create_agent", "approve")
            assert normal["can_remember"] is True and forced["can_remember"] is False
        finally:
            await app.state.configured_tools.close()
            await database.close()

    run(scenario())


async def stored_policy(database):
    async with database.session() as session:
        row = await session.scalar(select(Workspace).where(Workspace.uuid == "ws"))
        return ApprovalConfig.merged(row.approval_config), row.approval_config


def test_always_allow_is_written_to_the_workspace_and_applies_next_turn(tmp_path):
    async def scenario():
        database, app, agent, session = await start(tmp_path, thread={})
        try:
            approved, _ = await ask(session, "run_py", "approve_always")
            assert approved is True
            config, raw = await stored_policy(database)
            assert config.remembered() == {"run_py": ALLOW}
            # Booleans stay booleans, so an older app can still read the workspace.
            assert json.loads(raw)["update"] is False or json.loads(raw)["update"] is True
            names = await turn(session, agent)
            assert names["run_py"].requires_approval is False
            # A plain approval does not remember anything.
            await ask(session, "other_tool", "approve")
            assert "other_tool" not in (await stored_policy(database))[0].remembered()
        finally:
            await app.state.configured_tools.close()
            await database.close()

    run(scenario())


def test_always_allow_on_a_forced_tool_approves_once_and_remembers_nothing(tmp_path):
    async def scenario():
        database, app, agent, session = await start(tmp_path, thread={})
        try:
            before = (await stored_policy(database))[1]
            approved, _ = await ask(session, "create_agent", "approve_always")
            assert approved is True
            assert (await stored_policy(database))[1] == before
        finally:
            await app.state.configured_tools.close()
            await database.close()

    run(scenario())


def test_a_denied_always_answer_remembers_nothing_and_a_missing_workspace_is_harmless(tmp_path):
    async def scenario():
        database, app, agent, session = await start(tmp_path, thread={})
        try:
            approved, _ = await ask(session, "run_py", "deny")
            assert approved is False and (await stored_policy(database))[0].remembered() == {}
            approved, _ = await ask(session, "run_py", "approve_always", thread="no-such-thread")
            assert approved is True  # the approval stands even though nothing could be saved
            assert session.remember_pending == set()
        finally:
            await app.state.configured_tools.close()
            await database.close()

    run(scenario())


def test_an_approval_nobody_answers_is_denied_and_the_prompt_is_dismissed(tmp_path, monkeypatch):
    monkeypatch.setattr(websocket_module, "APPROVAL_TIMEOUT_SECONDS", 0.05)

    async def scenario():
        database, app, agent, session = await start(tmp_path, thread={})
        try:
            approved = await session._request_approval("turn-1", "th", Call("write_file"))
            assert approved is False
            frames = [f for f in session.socket.sent if f["type"] == "tool.approval.resolved"]
            assert frames and frames[-1]["data"]["decision"] == "timeout"
            assert session.pending == {} and session.remember_pending == set()
        finally:
            await app.state.configured_tools.close()
            await database.close()

    run(scenario())


def test_other_approval_paths_still_receive_a_plain_approve_for_approve_always():
    class Remote:
        def __init__(self):
            self.seen = []

        def handle_approval(self, approval_id, decision):
            self.seen.append(decision)
            return True

    async def scenario():
        socket = PeerSocket()
        remote = Remote()
        socket.app.state.remote_tools = remote
        session = WebSocketSession(socket)
        for decision in ("approve_always", "approve", "deny"):
            await session._approval("t", {"approval_id": "x", "decision": decision})
        assert remote.seen == ["approve", "approve", "deny"]

    run(scenario())


# --- the thread API and the remembered list ------------------------------------------------------------


def test_threads_carry_an_approval_config_through_the_api(tmp_path):
    async def scenario():
        async with api_client(tmp_path) as (client, app):
            workspace = (await client.post("/api/v1/workspaces", headers=auth(), json={"name": "W"})).json()
            policy = json.dumps({"update": "off", "tools": {"a": "allow"}})
            created = (await client.post("/api/v1/threads", headers=auth(), json={
                "workspaceUuid": workspace["uuid"], "title": "T", "approvalConfig": policy})).json()
            assert created["approvalConfig"] == policy
            fetched = (await client.get(f"/api/v1/threads/{created['uuid']}", headers=auth())).json()
            assert fetched["approvalConfig"] == policy
            changed = json.dumps({"read": "allow"})
            updated = (await client.put(f"/api/v1/threads/{created['uuid']}", headers=auth(),
                                        json={"approvalConfig": changed})).json()
            assert updated["approvalConfig"] == changed and updated["title"] == "T"
            listed = (await client.get(f"/api/v1/workspaces/{workspace['uuid']}/threads", headers=auth())).json()
            assert listed[0]["approvalConfig"] == changed

    run(scenario())


def test_saving_a_stale_workspace_form_does_not_wipe_a_remembered_permission(tmp_path):
    async def scenario():
        async with api_client(tmp_path) as (client, app):
            workspace = (await client.post("/api/v1/workspaces", headers=auth(), json={
                "name": "W", "approvalConfig": json.dumps({"update": True})})).json()
            url = f"/api/v1/workspaces/{workspace['uuid']}"
            # The user opens the form here, then chooses "Always allow" in a chat.
            stale_form = json.dumps({"update": True, "read": False})
            async with app.state.database.session() as session:
                row = await session.scalar(select(Workspace).where(Workspace.uuid == workspace["uuid"]))
                row.approval_config = ApprovalConfig.merged(row.approval_config).with_tool(
                    "write_file", ALLOW).to_json()
                await session.commit()
            # Saving the stale form keeps the remembered tool and takes the form's other changes.
            saved = (await client.put(url, headers=auth(), json={
                "name": "W2", "approvalConfig": stale_form})).json()
            config = ApprovalConfig.merged(saved["approvalConfig"])
            assert config.remembered() == {"write_file": ALLOW}
            assert config.read == ALLOW and saved["name"] == "W2"
            # A form that does name the tool wins for that tool (the user edited it).
            edited = json.dumps({"update": True, "tools": {"write_file": "ask"}})
            saved = (await client.put(url, headers=auth(), json={"name": "W2", "approvalConfig": edited})).json()
            assert ApprovalConfig.merged(saved["approvalConfig"]).policy_for("write_file") == ASK
            # Nothing remembered: the request is stored exactly as sent, including no config at all.
            await client.delete(f"{url}/permissions/write_file", headers=auth())
            saved = (await client.put(url, headers=auth(), json={"name": "W2"})).json()
            assert saved["approvalConfig"] is None

    run(scenario())


def test_remembered_permissions_can_be_listed_and_revoked(tmp_path):
    async def scenario():
        async with api_client(tmp_path) as (client, app):
            workspace = (await client.post("/api/v1/workspaces", headers=auth(), json={
                "name": "W", "approvalConfig": json.dumps({
                    "update": True, "tools": {"write_file": "allow", "run_command": "allow", "x": "ask"}}),
            })).json()
            base = f"/api/v1/workspaces/{workspace['uuid']}/permissions"
            listed = (await client.get(base, headers=auth())).json()
            assert [(i["tool"], i["policy"], i["operation"]) for i in listed] == [
                ("run_command", "allow", "update"), ("write_file", "allow", "update")]

            assert (await client.delete(f"{base}/write_file", headers=auth())).status_code == 204
            assert [i["tool"] for i in (await client.get(base, headers=auth())).json()] == ["run_command"]
            # The rest of the workspace's policy is untouched by a revoke.
            stored = (await client.get(f"/api/v1/workspaces/{workspace['uuid']}", headers=auth())).json()
            assert json.loads(stored["approvalConfig"])["tools"] == {"run_command": "allow", "x": "ask"}

            assert (await client.delete(f"{base}/write_file", headers=auth())).status_code == 404
            assert (await client.delete(f"{base}/x", headers=auth())).status_code == 404  # asks, not remembered
            assert (await client.get("/api/v1/workspaces/nope/permissions", headers=auth())).status_code == 404
            assert (await client.delete("/api/v1/workspaces/nope/permissions/a", headers=auth())).status_code == 404

    run(scenario())


def test_the_permission_routes_need_the_engine_token_and_are_closed_to_remote_peers(tmp_path):
    from subconscious_engine.hive.authz import HIVE_PEER, THIN_CLIENT, authorize_http

    async def scenario():
        async with api_client(tmp_path) as (client, app):
            assert (await client.get("/api/v1/workspaces/x/permissions")).status_code in {401, 403}

    run(scenario())
    for role in (THIN_CLIENT, HIVE_PEER):
        assert authorize_http(role, "GET", "/api/v1/workspaces/x/permissions") is False
        assert authorize_http(role, "DELETE", "/api/v1/workspaces/x/permissions/write_file") is False
