"""An agent's own workflow graph: the steps that guide it through its job.

An agent without a graph runs the engine's default router graph. An agent with one runs
exactly that graph for every turn, interactive or triggered. The format is the engine's
foreground ``GraphSchema`` (nodes are ``llm``, ``tool``, ``condition`` and ``end``; the
edges are each node's ordered ``transitions``), with these extra rules for agent graphs:

* the graph may loop (a retry or review cycle), bounded by ``max_steps``;
* template and predicate state keys must be ones a run can actually have;
* an ``llm`` node's tools may only be ``builtin:*``, ``builtin:<name>`` or
  ``registry-search:<scope>``, and its ``model`` must stay ``$request``;
* the agent's instructions are added automatically to every answering (``stream``) node.

State available to templates and predicates: ``user_context``, ``active_skills``,
``agent_name``, ``agent_instructions``, ``last_output`` (the text of the node that ran last)
and the ``output_state`` key of any ``llm`` node.
"""

from __future__ import annotations

import copy
import json
import re
from typing import Any

from subconscious_engine.graphs import GraphCompiler, GraphKind, GraphSchema
from subconscious_engine.graphs.schema import (
    ConditionNode, EndNode, LlmNode, ToolNode, _TEMPLATE,
)

MAX_GRAPH_CHARS = 100_000
MAX_NODES = 40
MAX_PROMPT_CHARS = 8_000
BASE_STATE_KEYS = frozenset({
    "user_context", "active_skills", "agent_name", "agent_instructions", "last_output",
})
_ALLOWED_TOOL_PREFIXES = ("builtin:", "registry-search:")

STARTER_GRAPH: dict[str, Any] = {
    "schema_version": 1,
    "graph_id": "agent.workflow",
    "kind": "foreground",
    "entry_node": "work",
    "description": "Do the job in one step, then finish. Add steps to guide the agent further.",
    "max_steps": 50,
    "nodes": [
        {
            "id": "work", "type": "llm", "model": "$request", "stream": True,
            "system_prompt": (
                "Do the job you were given, following your instructions. "
                "Active skills: {{ state.active_skills }}"),
            "tools": ["builtin:*"],
            "transitions": [{"target": "done"}],
        },
        {"id": "done", "type": "end", "transitions": []},
    ],
}


def starter_graph() -> dict[str, Any]:
    """A fresh copy of the one-step starter graph."""
    return copy.deepcopy(STARTER_GRAPH)


def _explain(error: Exception) -> str:
    """A short, readable message for a validation failure (pydantic's are long)."""
    errors = getattr(error, "errors", None)
    if callable(errors):
        try:
            parts = []
            for item in errors()[:4]:
                where = ".".join(str(p) for p in item.get("loc", ()) if p != "nodes")
                message = str(item.get("msg", "")).removeprefix("Value error, ")
                parts.append(f"{where}: {message}" if where else message)
            if parts:
                return "; ".join(parts)
        except Exception:  # noqa: BLE001 - fall back to str(error) below
            pass
    return str(error)


def parse_graph(raw: str | dict[str, Any]) -> dict[str, Any]:
    """The graph as a plain dict, or ValueError when it is not a JSON object."""
    if isinstance(raw, dict):
        return copy.deepcopy(raw)
    if not isinstance(raw, str) or not raw.strip():
        raise ValueError("The graph is empty.")
    if len(raw) > MAX_GRAPH_CHARS:
        raise ValueError(f"The graph is larger than {MAX_GRAPH_CHARS} characters.")
    try:
        value = json.loads(raw)
    except json.JSONDecodeError as problem:
        raise ValueError(f"The graph is not valid JSON: {problem}.") from problem
    if not isinstance(value, dict):
        raise ValueError("The graph must be a JSON object.")
    return value


def validate_agent_graph(raw: str | dict[str, Any]) -> GraphSchema:
    """Parse and check a graph for an agent; ValueError (readable) on any problem."""
    data = parse_graph(raw)
    try:
        schema = GraphSchema.model_validate(data)
    except ValueError as problem:
        raise ValueError(_explain(problem)) from problem
    if schema.kind is not GraphKind.FOREGROUND:
        raise ValueError("An agent's graph must have kind 'foreground'.")
    if len(schema.nodes) > MAX_NODES:
        raise ValueError(f"A graph may have at most {MAX_NODES} nodes.")

    produced = set(BASE_STATE_KEYS)
    for node in schema.nodes:
        if isinstance(node, LlmNode) and node.output_state:
            produced.add(node.output_state.split(".")[0])

    def check_key(path: str, where: str) -> None:
        if path.split(".")[0] not in produced:
            known = ", ".join(sorted(produced))
            raise ValueError(f"{where} uses state '{path}', which no node provides. Available: {known}.")

    for node in schema.nodes:
        for transition in node.transitions:
            if transition.when is not None:
                check_key(transition.when.path, f"A transition of '{node.id}'")
        if isinstance(node, LlmNode):
            if len(node.system_prompt) > MAX_PROMPT_CHARS:
                raise ValueError(f"The prompt of '{node.id}' is longer than {MAX_PROMPT_CHARS} characters.")
            if node.model != "$request":
                raise ValueError(f"'{node.id}': per-node models are not supported; leave model as '$request'.")
            for match in _TEMPLATE.finditer(node.system_prompt):
                check_key(match.group(1), f"The prompt of '{node.id}'")
            for ref in node.tools:
                if not ref.startswith(_ALLOWED_TOOL_PREFIXES):
                    raise ValueError(
                        f"'{node.id}': tool '{ref}' is not allowed. Use 'builtin:*', "
                        "'builtin:<tool name>' or 'registry-search:<scope>'.")
        elif isinstance(node, ToolNode):
            for value in node.arguments.values():
                if isinstance(value, str) and value.startswith("$state."):
                    check_key(value[len("$state."):], f"An argument of '{node.id}'")
    try:
        GraphCompiler().compile(schema)
    except Exception as problem:  # noqa: BLE001 - surface any compile problem as a validation error
        raise ValueError(f"The graph does not compile: {problem}") from problem
    return schema


def normalize(schema: GraphSchema) -> str:
    """The stored (canonical, compact) JSON form of a validated graph."""
    return json.dumps(schema.model_dump(mode="json"), separators=(",", ":"), ensure_ascii=False)


# --- editing ----------------------------------------------------------------------------------

_NODE_ID = re.compile(r"^[A-Za-z][A-Za-z0-9_-]{0,63}$")
_OPERATIONS = ("add_node", "update_node", "remove_node", "set_transitions", "set_entry", "set_meta")


def _find(nodes: list[dict[str, Any]], node_id: Any) -> dict[str, Any]:
    for node in nodes:
        if node.get("id") == node_id:
            return node
    known = ", ".join(str(n.get("id")) for n in nodes) or "none"
    raise ValueError(f"There is no node '{node_id}'. Nodes: {known}.")


def apply_edits(graph: dict[str, Any], operations: list[dict[str, Any]]) -> dict[str, Any]:
    """Apply ``operations`` in order to a copy of ``graph``; the result is not yet validated.

    Operations (each a dict with an ``op`` key):
    ``add_node`` {node}; ``update_node`` {id, fields} (cannot change ``id`` or ``type``);
    ``remove_node`` {id} (transitions into it are removed too); ``set_transitions``
    {id, transitions}; ``set_entry`` {id}; ``set_meta`` {description?, max_steps?, graph_id?}.
    """
    if not isinstance(operations, list) or not operations:
        raise ValueError("Pass at least one operation.")
    if len(operations) > 50:
        raise ValueError("Pass at most 50 operations at a time.")
    result = copy.deepcopy(graph)
    nodes: list[dict[str, Any]] = result.setdefault("nodes", [])
    for index, operation in enumerate(operations, start=1):
        if not isinstance(operation, dict):
            raise ValueError(f"Operation {index} must be an object.")
        kind = operation.get("op")
        label = f"Operation {index} ({kind})"
        try:
            if kind == "add_node":
                node = operation.get("node")
                if not isinstance(node, dict) or not _NODE_ID.match(str(node.get("id", ""))):
                    raise ValueError("'node' needs an 'id' (letters, digits, _ or -; starting with a letter).")
                if any(n.get("id") == node["id"] for n in nodes):
                    raise ValueError(f"A node '{node['id']}' already exists.")
                node.setdefault("transitions", [])
                nodes.append(copy.deepcopy(node))
            elif kind == "update_node":
                target = _find(nodes, operation.get("id"))
                fields = operation.get("fields")
                if not isinstance(fields, dict) or not fields:
                    raise ValueError("'fields' must be a non-empty object.")
                if "id" in fields or "type" in fields:
                    raise ValueError("A node's id and type cannot change; remove it and add a new one.")
                target.update(copy.deepcopy(fields))
            elif kind == "remove_node":
                target = _find(nodes, operation.get("id"))
                if result.get("entry_node") == target["id"]:
                    raise ValueError("The entry node cannot be removed; set another entry first.")
                nodes.remove(target)
                for other in nodes:
                    other["transitions"] = [
                        t for t in other.get("transitions", []) if t.get("target") != target["id"]]
            elif kind == "set_transitions":
                target = _find(nodes, operation.get("id"))
                transitions = operation.get("transitions")
                if not isinstance(transitions, list):
                    raise ValueError("'transitions' must be a list.")
                target["transitions"] = copy.deepcopy(transitions)
            elif kind == "set_entry":
                _find(nodes, operation.get("id"))
                result["entry_node"] = operation["id"]
            elif kind == "set_meta":
                changed = False
                for key in ("description", "max_steps", "graph_id"):
                    if key in operation:
                        result[key] = operation[key]
                        changed = True
                if not changed:
                    raise ValueError("Give description, max_steps or graph_id.")
            else:
                raise ValueError(f"Unknown op. Use one of: {', '.join(_OPERATIONS)}.")
        except ValueError as problem:
            raise ValueError(f"{label}: {problem}") from problem
    return result


def describe(schema: GraphSchema) -> str:
    """A compact text outline of the graph, for the model and for logs."""
    lines = [f"{schema.graph_id}: {schema.description or 'no description'} "
             f"(entry: {schema.entry_node}, max {schema.max_steps} steps)"]
    for node in schema.nodes:
        if isinstance(node, EndNode):
            lines.append(f"- {node.id} [end]")
            continue
        kind = ("llm" if isinstance(node, LlmNode) else "tool" if isinstance(node, ToolNode)
                else "condition" if isinstance(node, ConditionNode) else node.type)
        edges = ", ".join(
            f"{t.target}" + (f" if {t.when.path} {t.when.operator} {t.when.value!r}" if t.when else "")
            for t in node.transitions)
        lines.append(f"- {node.id} [{kind}] -> {edges}")
    return "\n".join(lines)
