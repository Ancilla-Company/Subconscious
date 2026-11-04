"""Agent-to-agent messaging: message_agent posts to another agent and returns its reply."""

import json

from sqlalchemy import select

from subconscious_engine.agents import AgentExecutionResult
from subconscious_engine.services.agent_message_tools import AgentMessageTools
from subconscious_engine.approval import ApprovalConfig
from subconscious_engine.storage.models import AgentRecord, ConversationThread, Message, Workspace

from test_api import run
from test_configured_tools import turn_fixture


class _ReplyAgent:
    """Every run just answers with a fixed line and records the prompt it saw."""

    def __init__(self, text):
        self.text, self.prompts = text, []

    async def execute(self, config, prompt, history, tools, approve, system_prompt=None, event_sink=None):
        self.prompts.append(prompt if isinstance(prompt, str) else prompt[0])
        await event_sink({"type": "model.delta", "delta": self.text})
        return AgentExecutionResult(self.text, [])


async def _seed_agent(database, uuid, name, workspace_id):
    async with database.session() as session:
        session.add(AgentRecord(uuid=uuid, name=name, instructions=f"You are {name}.",
                                default_model_id="echo", workspace_id=workspace_id,
                                approval_config=json.dumps({"tools": {"message_agent": "allow"}})))
        await session.commit()


def test_message_agent_posts_and_returns_reply(tmp_path):
    async def scenario():
        database, app, _ = await turn_fixture(tmp_path)
        try:
            app.state.agent_manager = _ReplyAgent("Smith here: done.")
            async with database.session() as session:
                ws = await session.scalar(select(Workspace))
                ws_id, ws_uuid = ws.id, ws.uuid
            await _seed_agent(database, "smith", "smith", ws_id)

            toolset = AgentMessageTools(app)
            tools = toolset.tools(ApprovalConfig(), workspace_uuid=ws_uuid, caller_agent_uuid=None)
            assert [t.name for t in tools] == ["message_agent"]

            result = await tools[0].function(agent="smith", content="Please handle the inbox.")
            assert result["ok"] is True
            assert result["agent"] == "smith"
            assert result["reply"] == "Smith here: done."

            # The target agent now has a standing chat thread with the inbound user message
            # (authored by the user: caller was None) and the agent's reply.
            async with database.session() as session:
                thread = await session.scalar(select(ConversationThread).where(
                    ConversationThread.agent_uuid == "smith", ConversationThread.kind == "chat"))
                assert thread is not None
                messages = (await session.scalars(select(Message).where(
                    Message.thread_id == thread.id).order_by(Message.id))).all()
            pairs = [(m.role, m.content, m.author_agent_uuid) for m in messages]
            assert ("user", "Please handle the inbox.", None) in pairs
            assert ("assistant", "Smith here: done.", "smith") in pairs
        finally:
            await app.state.configured_tools.close()
            await database.close()

    run(scenario())


def test_message_agent_rejects_unknown_and_empty(tmp_path):
    async def scenario():
        database, app, _ = await turn_fixture(tmp_path)
        try:
            async with database.session() as session:
                ws_uuid = (await session.scalar(select(Workspace))).uuid
            tools = AgentMessageTools(app).tools(
                ApprovalConfig(), workspace_uuid=ws_uuid, caller_agent_uuid=None)
            assert (await tools[0].function(agent="nobody", content="hi"))["ok"] is False
            assert (await tools[0].function(agent="nobody", content="  "))["ok"] is False
        finally:
            await app.state.configured_tools.close()
            await database.close()

    run(scenario())
