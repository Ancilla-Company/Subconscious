"""An agent's own workflow graph: validation, editing, execution, tools and REST."""

import json

import pytest
from sqlalchemy import select

from subconscious_engine.agents import AgentExecutionResult
from subconscious_engine.approval import ALLOW, NEVER_REMEMBER, ApprovalConfig, can_remember
from subconscious_engine.configuration.models import ModelConfig
from subconscious_engine.graph_engine import GraphEngine
from subconscious_engine.graphs import (
    GraphCompiler, GraphDependencies, GraphRuntimeState, GraphSchema, NodeResult,
)
from subconscious_engine.services import agent_graph_tools
from subconscious_engine.services.agent_graph_tools import AgentGraphTools
from subconscious_engine.services.agent_graphs import (
    apply_edits, normalize, starter_graph, validate_agent_graph,
)
from subconscious_engine.services.trigger_runner import _HeadlessSession
from subconscious_engine.storage.models import AgentRecord, Workspace
from subconscious_engine.telemetry import TelemetryStore
from subconscious_engine.tool_registry import PortableToolRegistry, ToolRegistryConfig
from subconscious_engine.api.websocket import WebSocketSession

from test_api import api_client, auth, run
from test_configured_tools import TurnSocket, turn_fixture


def graph(**changes):
    value = starter_graph()
    value.update(changes)
    return value


# --- validation -----------------------------------------------------------------------------------


def test_starter_graph_is_valid_and_round_trips():
    schema = validate_agent_graph(starter_graph())
    assert [node.id for node in schema.nodes] == ["work", "done"]
    assert validate_agent_graph(normalize(schema)).graph_id == "agent.workflow"


@pytest.mark.parametrize("change, message", [
    ({"kind": "subconscious"}, "foreground"),
    ({"nodes": []}, "node"),
])
def test_invalid_graph_shapes_are_refused_with_a_reason(change, message):
    with pytest.raises(ValueError, match=message):
        validate_agent_graph(graph(**change))


def test_state_keys_tools_and_models_are_checked_before_a_run_can_fail_on_them():
    def with_node(**fields):
        value = starter_graph()
        value["nodes"][0].update(fields)
        return value

    with pytest.raises(ValueError, match="no node provides"):
        validate_agent_graph(with_node(system_prompt="Use {{ state.typo }}"))
    with pytest.raises(ValueError, match="not allowed"):
        validate_agent_graph(with_node(tools=["mcp:some-server"]))
    with pytest.raises(ValueError, match="per-node models"):
        validate_agent_graph(with_node(model="gpt-other"))
    broken_edge = starter_graph()
    broken_edge["nodes"][0]["transitions"] = [
        {"target": "done", "when": {"path": "nothing_sets_this", "operator": "truthy"}}]
    with pytest.raises(ValueError, match="nothing_sets_this"):
        validate_agent_graph(broken_edge)
    # A key one node saves is available to the others.
    ok = starter_graph()
    ok["nodes"][0]["output_state"] = "verdict"
    ok["nodes"][0]["transitions"] = [
        {"target": "work", "when": {"path": "verdict", "operator": "equals", "value": "retry"}},
        {"target": "done"}]
    assert validate_agent_graph(ok)  # a retry loop is allowed


# --- editing --------------------------------------------------------------------------------------


def test_edits_apply_in_order_and_are_all_or_nothing():
    edited = apply_edits(starter_graph(), [
        {"op": "add_node", "node": {
            "id": "review", "type": "llm", "system_prompt": "Review: {{ state.last_output }}",
            "stream": False, "transitions": [{"target": "done"}]}},
        {"op": "set_transitions", "id": "work", "transitions": [{"target": "review"}]},
        {"op": "set_meta", "description": "work then review"},
    ])
    schema = validate_agent_graph(edited)
    assert [n.id for n in schema.nodes] == ["work", "done", "review"]
    assert schema.description == "work then review"

    original = starter_graph()
    with pytest.raises(ValueError, match="Operation 2"):
        apply_edits(original, [
            {"op": "set_meta", "description": "changed"},
            {"op": "update_node", "id": "missing", "fields": {"stream": False}},
        ])
    assert original == starter_graph()  # nothing was applied to the input


def test_removing_a_node_drops_edges_into_it_and_protects_the_entry():
    with pytest.raises(ValueError, match="entry node"):
        apply_edits(starter_graph(), [{"op": "remove_node", "id": "work"}])
    graph_with_review = apply_edits(starter_graph(), [
        {"op": "add_node", "node": {"id": "extra", "type": "end", "transitions": []}},
        {"op": "set_transitions", "id": "work", "transitions": [{"target": "extra"}, {"target": "done"}]},
        {"op": "remove_node", "id": "extra"},
    ])
    work = next(n for n in graph_with_review["nodes"] if n["id"] == "work")
    assert [t["target"] for t in work["transitions"]] == ["done"]
    with pytest.raises(ValueError, match="id and type cannot change"):
        apply_edits(starter_graph(), [{"op": "update_node", "id": "work", "fields": {"type": "end"}}])


# --- execution ------------------------------------------------------------------------------------


def test_a_loop_with_no_way_out_stops_at_the_step_cap():
    looping = GraphSchema.model_validate({
        "schema_version": 1, "graph_id": "loopy", "kind": "foreground", "entry_node": "a",
        "max_steps": 5,
        "nodes": [
            {"id": "a", "type": "condition", "transitions": [{"target": "b"}]},
            {"id": "b", "type": "condition", "transitions": [{"target": "a"}, {"target": "end"}]},
            {"id": "end", "type": "end", "transitions": []},
        ]})

    async def idle(node, *_):
        return NodeResult()

    async def scenario():
        with pytest.raises(RuntimeError, match="more than 5 steps"):
            await GraphCompiler().compile(looping).run(
                GraphRuntimeState(), GraphDependencies(idle, idle))

    run(scenario())


class _Manager:
    """Records the system prompt of every node and answers with the node's own name."""

    def __init__(self):
        self.prompts = []

    async def execute(self, config, prompt, history, tools, approve, system_prompt=None, event_sink=None):
        self.prompts.append(system_prompt)
        text = f"answer-{len(self.prompts)}"
        if event_sink is not None:
            await event_sink({"type": "model.delta", "delta": text})
        return AgentExecutionResult(text, [], 3, 2)


def _engine(tmp_path, manager):
    async def build():
        telemetry = TelemetryStore(tmp_path / "t.db")
        await telemetry.initialize()
        default = {"schema_version": 1, "graph_id": "default", "kind": "foreground", "entry_node": "a",
                   "nodes": [{"id": "a", "type": "llm", "system_prompt": "Default.", "stream": True,
                              "transitions": [{"target": "z"}]},
                             {"id": "z", "type": "end", "transitions": []}]}
        meta = {"schema_version": 1, "graph_id": "meta", "kind": "subconscious", "entry_node": "z",
                "nodes": [{"id": "z", "type": "end", "transitions": []}]}
        return GraphEngine(telemetry, PortableToolRegistry(ToolRegistryConfig()),
                           GraphSchema.model_validate(default), GraphSchema.model_validate(meta), manager)
    return build()


def test_agent_graph_runs_instead_of_the_default_and_answering_nodes_get_the_instructions(tmp_path):
    async def scenario():
        manager = _Manager()
        engine = await _engine(tmp_path, manager)
        custom = validate_agent_graph({
            "schema_version": 1, "graph_id": "agent.job", "kind": "foreground", "entry_node": "plan",
            "nodes": [
                {"id": "plan", "type": "llm", "system_prompt": "Plan the work.", "stream": False,
                 "output_state": "plan", "transitions": [{"target": "act"}]},
                {"id": "act", "type": "llm", "system_prompt": "Do it. Plan: {{ state.plan }}",
                 "stream": True, "transitions": [{"target": "done"}]},
                {"id": "done", "type": "end", "transitions": []}]})
        events = []

        async def sink(event):
            events.append(event)

        model = ModelConfig(id="m", provider="subconscious", model="m")
        result = await engine.run_conscious(
            model, "go", [], [], lambda call: None,
            state={"agent_instructions": "Apply to jobs politely."}, event_sink=sink,
            graph=GraphCompiler().compile(custom))
        assert result.text == "answer-2"
        # The silent planning node is untouched; the answering node got the instructions.
        assert "Agent instructions" not in manager.prompts[0]
        assert manager.prompts[1] == "Do it. Plan: answer-1\n\nAgent instructions:\nApply to jobs politely."
        started = [e["graph_id"] for e in events if e["type"] == "run.started"]
        assert started == ["agent.job"]
        assert [e["node_id"] for e in events if e["type"] == "node.started"] == ["plan", "act", "done"]

        # With no graph given, the engine's default still runs (and also gets the instructions).
        manager.prompts.clear()
        await engine.run_conscious(model, "go", [], [], lambda call: None,
                                   state={"agent_instructions": "Be brief."})
        assert manager.prompts == ["Default.\n\nAgent instructions:\nBe brief."]

    run(scenario())


def test_a_whole_turn_follows_the_agents_graph_including_a_tool_step(tmp_path):
    async def scenario():
        manager = _Manager()
        engine = await _engine(tmp_path, manager)
        database, app, _ = await turn_fixture(tmp_path, graph=engine)
        try:
            workflow = validate_agent_graph({
                "schema_version": 1, "graph_id": "agent.todos", "kind": "foreground",
                "entry_node": "fetch",
                "nodes": [
                    {"id": "fetch", "type": "tool", "tool": "list_todos", "arguments": {},
                     "transitions": [{"target": "report"}]},
                    {"id": "report", "type": "llm", "stream": True, "tools": [],
                     "system_prompt": "Report on: {{ state.last_output }}",
                     "transitions": [{"target": "done"}]},
                    {"id": "done", "type": "end", "transitions": []}]})
            async with database.session() as session:
                workspace = await session.scalar(select(Workspace))
                session.add(AgentRecord(
                    uuid="agent-1", name="smith", instructions="You are smith.", workspace_id=workspace.id,
                    graph_config=normalize(workflow)))
                await session.commit()

            session = WebSocketSession(TurnSocket(app))
            outcome = await session._run_turn(
                "t1", {"content": "go", "workspace_uuid": "ws", "agent_uuid": "agent-1"})
            assert outcome == ("done", None), session.socket.sent

            nodes = [f["data"]["node_id"] for f in session.socket.sent
                     if f["type"] == "agui.event" and f["data"].get("type") == "node.started"]
            assert nodes == ["fetch", "report", "done"]
            # The tool step ran the real tool and was reported like any other tool call.
            calls = [f["data"] for f in session.socket.sent if f["type"] == "chat.tool_call"]
            assert calls and calls[-1]["tool_name"] == "list_todos" and calls[-1]["status"] == "completed"
            # The next node saw its output, and got the agent's instructions.
            assert manager.prompts[0].startswith("Report on: ")
            assert "todos" in manager.prompts[0]
            assert manager.prompts[0].endswith("Agent instructions:\nYou are smith.")
        finally:
            await app.state.configured_tools.close()
            await database.close()

    run(scenario())


def test_a_failing_tool_step_does_not_abort_the_graph(tmp_path):
    async def scenario():
        manager = _Manager()
        engine = await _engine(tmp_path, manager)
        database, app, _ = await turn_fixture(tmp_path, graph=engine)
        try:
            # The tool node names a tool that is not available to this agent: the graph tool
            # runner cannot run it and must report a failure without aborting the turn.
            workflow = validate_agent_graph({
                "schema_version": 1, "graph_id": "agent.broken", "kind": "foreground",
                "entry_node": "fetch",
                "nodes": [
                    {"id": "fetch", "type": "tool", "tool": "no_such_tool", "arguments": {},
                     "transitions": [{"target": "report"}]},
                    {"id": "report", "type": "llm", "stream": True, "tools": [],
                     "system_prompt": "Report on: {{ state.last_output }}",
                     "transitions": [{"target": "done"}]},
                    {"id": "done", "type": "end", "transitions": []}]})
            async with database.session() as session:
                workspace = await session.scalar(select(Workspace))
                session.add(AgentRecord(
                    uuid="agent-1", name="smith", instructions="You are smith.",
                    workspace_id=workspace.id, graph_config=normalize(workflow)))
                await session.commit()

            session = WebSocketSession(TurnSocket(app))
            outcome = await session._run_turn(
                "t1", {"content": "go", "workspace_uuid": "ws", "agent_uuid": "agent-1"})

            # The turn finished rather than dying on the tool failure.
            assert outcome == ("done", None), session.socket.sent
            # Every node still ran, including the one after the failed tool step.
            nodes = [f["data"]["node_id"] for f in session.socket.sent
                     if f["type"] == "agui.event" and f["data"].get("type") == "node.started"]
            assert nodes == ["fetch", "report", "done"]
            # The failed step got a terminal failed event (no stuck card).
            calls = [f["data"] for f in session.socket.sent if f["type"] == "chat.tool_call"]
            assert calls and calls[-1]["tool_name"] == "no_such_tool"
            assert calls[-1]["status"] == "failed" and calls[-1]["error"]
            # The next node still received the failed step's structured error as its input.
            assert manager.prompts[0].startswith("Report on: ")
            assert "error" in manager.prompts[0]
        finally:
            await app.state.configured_tools.close()
            await database.close()

    run(scenario())


# --- the assistant's tools ---------------------------------------------------------------------


async def _seed(database, **fields):
    async with database.session() as session:
        workspace = await session.scalar(select(Workspace))
        session.add(AgentRecord(uuid="agent-1", name="smith", workspace_id=workspace.id, **fields))
        await session.commit()
        return workspace.uuid


def test_graph_tools_read_edit_reset_and_always_force_approval(tmp_path):
    async def scenario():
        database, app, _ = await turn_fixture(tmp_path)
        try:
            workspace = await _seed(database)
            announced = []

            async def publish(event_type, data):
                announced.append(event_type)

            toolset = AgentGraphTools(database, publish)
            tools = {t.name: t for t in toolset.tools(
                ApprovalConfig(create=False, read=False, update=False, delete=False),
                workspace_uuid=workspace)}
            assert set(tools) == agent_graph_tools.FORCED_APPROVAL | agent_graph_tools.READ_ONLY
            # Even with every approval switched off, changing a workflow asks; reading does not.
            for name in agent_graph_tools.FORCED_APPROVAL:
                assert tools[name].requires_approval is True, name
            for name in agent_graph_tools.READ_ONLY:
                assert tools[name].requires_approval is False, name

            shown = await tools["get_agent_graph"].function("smith")
            assert shown["ok"] and shown["isCustom"] is False and shown["graph"]["entry_node"] == "work"

            added = await tools["edit_agent_graph"].function("smith", [
                {"op": "add_node", "node": {"id": "check", "type": "llm", "stream": False,
                                            "system_prompt": "Check: {{ state.last_output }}",
                                            "output_state": "verdict",
                                            "transitions": [{"target": "done"}]}},
                {"op": "set_transitions", "id": "work", "transitions": [{"target": "check"}]}])
            assert added["ok"] and added["isCustom"] and "check" in added["outline"]
            assert (await tools["get_agent_graph"].function("smith"))["isCustom"] is True

            # A bad edit is refused with the reason and leaves the saved graph alone.
            refused = await tools["edit_agent_graph"].function("smith", [
                {"op": "update_node", "id": "check", "fields": {"system_prompt": "{{ state.nope }}"}}])
            assert refused["ok"] is False and "no node provides" in refused["error"]
            assert "check" in (await tools["get_agent_graph"].function("smith"))["outline"]

            assert (await tools["check_agent_graph"].function(starter_graph()))["ok"] is True
            assert (await tools["check_agent_graph"].function({"kind": "foreground"}))["ok"] is False

            assert (await tools["reset_agent_graph"].function("smith"))["isCustom"] is False
            assert (await tools["get_agent_graph"].function("smith"))["isCustom"] is False
            assert (await tools["get_agent_graph"].function("nobody"))["ok"] is False
            assert announced == ["agent.updated", "agent.updated"]
        finally:
            await app.state.configured_tools.close()
            await database.close()

    run(scenario())


def test_agent_skills_must_exist_and_an_empty_list_inherits(tmp_path):
    from subconscious_engine.api.extra_schemas import UpsertSkillRequest
    from subconscious_engine.services.skills import SkillService

    async def scenario():
        database, app, _ = await turn_fixture(tmp_path)
        try:
            workspace = await _seed(database)
            async with database.session() as session:
                await SkillService(session).create(
                    UpsertSkillRequest(name="Apply", sourceType="text", instructions="steps"))
            tools = {t.name: t for t in AgentGraphTools(database).tools(
                ApprovalConfig(), workspace_uuid=workspace)}
            bad = await tools["set_agent_skills"].function("smith", ["nope"])
            assert bad["ok"] is False and "Unknown skills: nope" in bad["error"]
            good = await tools["set_agent_skills"].function("smith", ["apply"])
            assert good == {"ok": True, "agent": "smith", "skills": ["Apply"]}  # stored with its real name
            cleared = await tools["set_agent_skills"].function("smith", [])
            assert cleared["skills"] is None
        finally:
            await app.state.configured_tools.close()
            await database.close()

    run(scenario())


def test_an_unattended_run_can_never_edit_agents_even_when_allowed():
    allowing = ApprovalConfig(tools={
        name: ALLOW for name in (*agent_graph_tools.FORCED_APPROVAL, "create_agent", "recall")})
    # They cannot be remembered as "always allow"...
    assert agent_graph_tools.FORCED_APPROVAL <= NEVER_REMEMBER
    assert not any(can_remember(name) for name in agent_graph_tools.FORCED_APPROVAL)

    class Call:
        def __init__(self, name):
            self.tool_name = name

    async def scenario():
        session = _HeadlessSession.__new__(_HeadlessSession)
        session._approval = allowing
        # ...and a run with nobody watching refuses them even if the config says allow.
        for name in ("edit_agent_graph", "set_agent_graph", "reset_agent_graph", "create_agent"):
            assert await session._request_approval("t", "th", Call(name)) is False, name
        assert await session._request_approval("t", "th", Call("recall")) is True

    run(scenario())


# --- REST -----------------------------------------------------------------------------------------


def test_graph_is_validated_on_save_served_and_cleared_over_rest(tmp_path):
    async def scenario():
        async with api_client(tmp_path) as (client, _):
            template = (await client.get("/api/v1/agent-graphs/template", headers=auth())).json()["graph"]
            assert template["entry_node"] == "work"

            checked = (await client.post("/api/v1/agent-graphs/validate", headers=auth(),
                                         json={"graph": template})).json()
            assert checked["ok"] is True and "work" in checked["outline"]
            broken = (await client.post("/api/v1/agent-graphs/validate", headers=auth(),
                                        json={"graph": {**template, "entry_node": "ghost"}})).json()
            assert broken["ok"] is False and "entry_node" in broken["error"]

            bad = await client.post("/api/v1/agents", headers=auth(), json={
                "name": "Bad", "graphConfig": json.dumps({**template, "entry_node": "ghost"})})
            assert bad.status_code == 400
            not_json = await client.post("/api/v1/agents", headers=auth(), json={
                "name": "Bad", "graphConfig": "{nope"})
            assert not_json.status_code == 400

            created = await client.post("/api/v1/agents", headers=auth(), json={
                "name": "Worker", "graphConfig": json.dumps(template), "skillsConfig": '["a", " "]'})
            assert created.status_code == 201
            agent = created.json()
            assert agent["skillsConfig"] == '["a"]'
            assert json.loads(agent["graphConfig"])["graph_id"] == "agent.workflow"

            effective = (await client.get(f"/api/v1/agents/{agent['uuid']}/graph", headers=auth())).json()
            assert effective["isCustom"] is True and effective["graph"]["entry_node"] == "work"

            # Updating something else leaves the graph; sending null returns to the default.
            renamed = await client.put(f"/api/v1/agents/{agent['uuid']}", headers=auth(),
                                       json={"description": "x"})
            assert renamed.json()["graphConfig"] == agent["graphConfig"]
            cleared = await client.put(f"/api/v1/agents/{agent['uuid']}", headers=auth(),
                                       json={"graphConfig": None})
            assert cleared.json()["graphConfig"] is None
            after = (await client.get(f"/api/v1/agents/{agent['uuid']}/graph", headers=auth())).json()
            assert after["isCustom"] is False
            assert (await client.get("/api/v1/agents/none/graph", headers=auth())).status_code == 404

    run(scenario())
