"""End-to-end: a trigger runs its agent headlessly, authored and self-provisioned."""

import json

from sqlalchemy import select

from subconscious_engine.agents import AgentExecutionResult
from subconscious_engine.services.trigger_runner import TriggerRunner
from subconscious_engine.storage.models import AgentRecord, ConversationThread, Message, Workspace

from test_api import run
from test_configured_tools import turn_fixture


class _Call:
    def __init__(self, name):
        self.tool_call_id, self.tool_name = "c1", name

    def args_as_dict(self):
        return {}


class _CapturingAgent:
    """Records the system prompt, probes the unattended approver, then answers."""

    def __init__(self):
        self.system_prompt = None
        self.approvals = {}

    async def execute(self, config, prompt, history, tools, approve, system_prompt=None, event_sink=None):
        self.system_prompt = system_prompt
        # A delete tool the agent was NOT granted (the fixture workspace allows read/update
        # but not delete, and the agent adds no delete grant): the approver must deny it.
        self.approvals["forget_all"] = await approve(_Call("forget_all"))
        # A tool the agent explicitly granted (allow): the approver permits it.
        self.approvals["recall"] = await approve(_Call("recall"))
        await event_sink({"type": "model.delta", "delta": "Applied to 3 jobs."})
        return AgentExecutionResult("Applied to 3 jobs.", [])


class _Trigger:
    def __init__(self, agent_uuid):
        self.uuid = "trig-1"
        self.agent_uuid = agent_uuid
        self.workspace_uuid = "ws"
        self.thread_uuid = None  # fresh agent_run thread per firing
        self.name = "Job search"
        self.kind = "schedule"
        self.spec = json.dumps({"mode": "interval", "seconds": 5400})
        self.prompt = "Search LinkedIn and apply."


def test_trigger_runs_agent_headless_authored_and_self_provisioned(tmp_path):
    async def scenario():
        database, app, _ = await turn_fixture(tmp_path)
        try:
            agent = _CapturingAgent()
            app.state.agent_manager = agent
            # An agent that grants exactly one tool (recall) for its unattended runs.
            async with database.session() as session:
                workspace = await session.scalar(select(Workspace))
                session.add(AgentRecord(
                    uuid="agent-1", name="smith", instructions="You are the job-search agent.",
                    default_model_id="echo", workspace_id=workspace.id,
                    approval_config=json.dumps({"tools": {"recall": "allow"}})))
                await session.commit()

            outcome, error = await TriggerRunner(app).run(_Trigger("agent-1"))
            assert outcome == "done", error

            async with database.session() as session:
                threads = (await session.scalars(select(ConversationThread))).all()
                # A fresh agent_run thread, bound to the agent.
                agent_thread = next(t for t in threads if t.kind == "agent_run")
                assert agent_thread.agent_uuid == "agent-1"
                messages = (await session.scalars(select(Message).where(
                    Message.thread_id == agent_thread.id).order_by(Message.id))).all()

            roles = [(m.role, m.author_agent_uuid) for m in messages]
            # The user prompt is the human/trigger; the assistant reply is authored by the agent.
            assert ("user", None) in roles
            assert ("assistant", "agent-1") in roles

            # The agent's instructions reached the model as its system prompt.
            assert agent.system_prompt is not None
            assert "job-search agent" in agent.system_prompt

            # Unattended approval: granted tool allowed, everything else denied.
            assert agent.approvals == {"forget_all": False, "recall": True}
        finally:
            await app.state.configured_tools.close()
            await database.close()

    run(scenario())
