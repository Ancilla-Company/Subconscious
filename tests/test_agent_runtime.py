"""Agent-config resolution: workspace -> agent -> thread precedence."""

import json

from subconscious_engine.approval import ALLOW, ASK, ApprovalConfig
from subconscious_engine.services.agent_runtime import resolve_agent_run
from subconscious_engine.storage.models import AgentRecord


def _agent(**kw) -> AgentRecord:
    base = dict(uuid="a1", name="smith", instructions="Be smith.",
                default_model_id="agent-model", tools_config=None, approval_config=None,
                enabled=True)
    base.update(kw)
    return AgentRecord(**base)


def test_instructions_and_model_come_from_the_agent() -> None:
    run = resolve_agent_run(
        _agent(),
        workspace_tools_config=None, thread_tools_config=None,
        workspace_approval_config=None, thread_approval_config=None)
    assert run.agent_uuid == "a1"
    assert run.name == "smith"
    assert run.instructions == "Be smith."
    assert run.default_model_id == "agent-model"


def test_tools_config_folds_workspace_then_agent_then_thread() -> None:
    workspace = json.dumps({"builtin": {"files": {"enabled": True}}})
    agent = json.dumps({"builtin": {"web": {"enabled": True}}})
    thread = json.dumps({"builtin": {"files": {"enabled": False}}})
    run = resolve_agent_run(
        _agent(tools_config=agent),
        workspace_tools_config=workspace, thread_tools_config=thread,
        workspace_approval_config=None, thread_approval_config=None)
    merged = json.loads(run.tools_config)
    # web came from the agent, files from the workspace but overridden by the thread.
    assert merged["builtin"]["web"]["enabled"] is True
    assert merged["builtin"]["files"]["enabled"] is False


def test_approval_agent_allows_then_thread_can_tighten() -> None:
    # Agent grants a tool (unattended runs rely on this); the thread leaves it alone.
    agent_cfg = ApprovalConfig(tools={"run_command": ALLOW}).to_json()
    run = resolve_agent_run(
        _agent(approval_config=agent_cfg),
        workspace_tools_config=None, thread_tools_config=None,
        workspace_approval_config=None, thread_approval_config=None)
    assert run.approval.policy_for("run_command") == ALLOW
    assert run.approval.requires("run_command") is False

    # A thread scope that sets the tool back to ask wins (narrowest).
    thread_cfg = ApprovalConfig(tools={"run_command": ASK}).to_json()
    tightened = resolve_agent_run(
        _agent(approval_config=agent_cfg),
        workspace_tools_config=None, thread_tools_config=None,
        workspace_approval_config=None, thread_approval_config=thread_cfg)
    assert tightened.approval.requires("run_command") is True
