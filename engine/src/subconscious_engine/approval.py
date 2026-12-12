"""Safe-by-default human approval policy and CRUD tool classification."""

from collections.abc import Mapping
from dataclasses import dataclass
from typing import Any
import json
import logging
_LOG = logging.getLogger(__name__)

CREATE = "create"
READ = "read"
UPDATE = "update"
DELETE = "delete"
# Source-compatible names for older integrations.
QUERY = READ
MUTATION = UPDATE

_EXPLICIT: dict[str, str] = {
    "calculate": READ, "convert_units": READ, "convert_timezone": READ,
    "remember": CREATE, "search_knowledge": READ, "inspect_workspace_file": READ,
    "complete_todo": UPDATE, "replace_in_file": UPDATE, "run_command": UPDATE,
    "forget": DELETE, "forget_all": DELETE,
    # Web tools (tools.web_tools): a page read is a read; an arbitrary API call may change things.
    "fetch_url": READ, "http_request": UPDATE,
    # Linked accounts and agent access (services.connection_tools / services.agent_access_tools).
    "add_connection": CREATE, "remove_connection": DELETE, "sign_in_connection": UPDATE,
    "request_connection_credential": UPDATE,
    "list_connections": READ, "search_connection_providers": READ,
    "get_agent_access": READ, "list_agent_triggers": READ,
    "set_agent_directories": UPDATE, "set_agent_tool_groups": UPDATE,
    "grant_agent_connection": UPDATE, "revoke_agent_connection": UPDATE,
    "create_agent_trigger": CREATE, "update_agent_trigger": UPDATE, "delete_agent_trigger": DELETE,
    # Tool/skill management (see services.tool_management; approval is forced for these anyway).
    "test_configured_tool": UPDATE, "connect_tool": UPDATE, "disconnect_tool": UPDATE,
    "add_mcp_server": CREATE, "add_cli_tool": CREATE, "create_skill": CREATE,
    "update_configured_tool": UPDATE, "update_skill": UPDATE,
    "remove_configured_tool": DELETE, "remove_skill": DELETE,
    "list_configured_tools": READ, "get_configured_tool": READ, "list_skills": READ, "get_skill_info": READ,
    # Agent management (see services.agent_tools; approval is forced for the mutating ones).
    "create_agent": CREATE, "update_agent": UPDATE, "delete_agent": DELETE,
    "list_agents": READ, "get_agent": READ,
    # Agent workflow graphs and skills (services.agent_graph_tools; approval is forced for the
    # changing ones).
    "get_agent_graph": READ, "check_agent_graph": READ, "set_agent_graph": UPDATE,
    "edit_agent_graph": UPDATE, "reset_agent_graph": UPDATE, "set_agent_skills": UPDATE,
    # Persistent ACP agent sessions (services.acp_session_tools). Ending one never asks.
    "start_agent_session": UPDATE, "send_agent_session": UPDATE, "end_agent_session": UPDATE,
    "list_agent_sessions": READ,
    # Desktop control (desktop.tools). Approving desktop_request_control is the consent for the
    # rest of the group, which is gated by the session instead of asking on every call.
    "desktop_request_control": UPDATE, "desktop_end_control": UPDATE, "desktop_capabilities": READ,
    "desktop_observe": READ, "desktop_list_windows": READ, "desktop_wait": READ,
    # The meeting note taker (meetings.tools); turning it on is always the user's decision.
    "get_meeting_notes_status": READ, "enable_meeting_notes": UPDATE, "disable_meeting_notes": UPDATE,
    # Custom app themes (services.theme_tools): cosmetic and reversible, so none forces approval.
    "theme_list": READ, "theme_get": READ, "theme_create": CREATE, "theme_update": UPDATE,
    "theme_delete": DELETE, "theme_apply": UPDATE, "theme_set_borders": UPDATE,
}
# Read-only tools that exist only because of the Subconscious platform: they read the app's
# own state (workspace data, configuration, skills, the files the user put in this turn) or are
# pure computation. They never need a human decision, whatever the user's read policy says.
# Not included on purpose: filesystem tools (they read any path on the machine), weather
# (network), and everything that creates, changes, deletes or runs something.
PLATFORM_READ_TOOLS: frozenset[str] = frozenset({
    # tool and skill management (listing only; the mutating ones stay approval-gated)
    "list_configured_tools", "get_configured_tool", "list_skills", "get_skill_info", "read_skill",
    "list_agent_sessions", "list_agents", "get_agent", "get_agent_graph", "check_agent_graph",
    "list_connections", "get_agent_access", "list_agent_triggers",
    # workspace data
    "list_todos", "recall", "list_memories", "list_contacts", "find_contact",
    "search_knowledge", "search_knowledge_graph",
    # this turn's context
    "list_context_files", "read_context_file", "read_attachment",
    # pure computation
    "get_current_time", "get_current_date", "convert_timezone", "list_common_timezones",
    "calculate", "convert_units", "list_supported_units",
    # reports what desktop control supports; touches nothing
    "desktop_capabilities",
    "get_meeting_notes_status",
    # the app's themes (reading only)
    "theme_list", "theme_get",
})
_PREFIXES: tuple[tuple[str, str], ...] = (
    (("add_", "create_", "insert_", "new_"), CREATE),
    (("get_", "list_", "read_", "find_", "search_", "fetch_", "check_",
      "view_", "show_", "describe_", "lookup_", "recall"), READ),
    (("delete_", "remove_", "forget_", "purge_"), DELETE),
    (("update_", "edit_", "set_", "replace_", "complete_", "run_", "write_",
      "move_", "copy_", "rename_"), UPDATE),
)


def is_platform_read_tool(tool_name: str) -> bool:
    """True for a built-in, read-only platform tool. Prefixed (MCP/remote) names never match."""
    return "__" not in tool_name and tool_name in PLATFORM_READ_TOOLS


def classify_operation(tool_name: str) -> str:
    # Remote tools are named "<node alias>__<tool>"; classify by the tool itself.
    tool_name = tool_name.rpartition("__")[2] or tool_name
    explicit = _EXPLICIT.get(tool_name)
    if explicit is not None:
        return explicit
    for prefixes, operation in _PREFIXES:
        if tool_name.startswith(prefixes):
            return operation
    return UPDATE


# --- policies ---------------------------------------------------------------------------------

OFF = "off"  # the model never sees the tool
ASK = "ask"  # the user decides each call
ALLOW = "allow"  # runs without asking
POLICIES: tuple[str, ...] = (OFF, ASK, ALLOW)
OPERATIONS: tuple[str, ...] = (CREATE, READ, UPDATE, DELETE)

# Tools whose builders force approval whatever the policy says: they change the app's own
# configuration, run code, or drive the user interface. They cannot be remembered with "always
# allow". A test keeps this a superset of the sets the builders use.
NEVER_REMEMBER: frozenset[str] = frozenset({
    # services.tool_management.FORCED_APPROVAL
    "add_mcp_server", "add_cli_tool", "update_configured_tool", "remove_configured_tool",
    "test_configured_tool", "connect_tool", "disconnect_tool", "create_skill", "update_skill",
    "remove_skill",
    # services.agent_tools.FORCED_APPROVAL
    "create_agent", "update_agent", "delete_agent",
    # services.agent_graph_tools.FORCED_APPROVAL
    "set_agent_graph", "edit_agent_graph", "reset_agent_graph", "set_agent_skills",
    # api.websocket._UI_TOOL_NAMES
    "set_ui_theme_color", "set_ui_lighting_mode", "open_ui_workspace_file", "navigate_ui",
    "set_workspace_builtin_tool_enabled",
    # desktop.tools.FORCED_APPROVAL: letting an assistant drive the screen is always the user's call
    "desktop_request_control",
    "enable_meeting_notes",
    # services.connection_tools.FORCED_APPROVAL: linking an account is always the user's decision
    "add_connection", "remove_connection", "sign_in_connection", "request_connection_credential",
    # services.agent_access_tools.FORCED_APPROVAL: what an agent may reach, and when it runs alone
    "set_agent_directories", "set_agent_tool_groups", "grant_agent_connection", "revoke_agent_connection",
    "create_agent_trigger", "update_agent_trigger", "delete_agent_trigger",
})
MAX_TOOL_NAME = 200
MAX_TOOL_POLICIES = 500


def can_remember(tool_name: str) -> bool:
    """Whether "always allow" may be recorded for this tool."""
    return tool_name not in NEVER_REMEMBER and tool_name.rpartition("__")[2] not in NEVER_REMEMBER


def _policy(value: Any) -> str:
    """A stored value as a policy. Booleans are the old format (true asks, false allows); a
    value that is not understood asks, the safe side."""
    if isinstance(value, bool):
        return ASK if value else ALLOW
    if isinstance(value, str) and value.strip().casefold() in POLICIES:
        return value.strip().casefold()
    return ASK


def _parse(raw: Any) -> dict[str, Any]:
    if isinstance(raw, dict):
        return raw
    if not raw:
        return {}
    try:
        value = json.loads(raw)
    except (TypeError, json.JSONDecodeError):
        _LOG.warning("approval._parse: handled (TypeError, json.JSONDecodeError); continuing with fallback", exc_info=True)
        return {}
    return value if isinstance(value, dict) else {}


def _explicit(raw: Any) -> tuple[dict[str, str], dict[str, str]]:
    """The operation and tool policies one scope sets, and nothing it leaves unset."""
    value = _parse(raw)
    operations: dict[str, str] = {}
    # Older configs: ``query`` is read, ``mutation`` is create, update and delete.
    if "query" in value:
        operations[READ] = _policy(value["query"])
    if "mutation" in value:
        for operation in (CREATE, UPDATE, DELETE):
            operations[operation] = _policy(value["mutation"])
    for operation in OPERATIONS:
        if operation in value:
            operations[operation] = _policy(value[operation])
    tools: dict[str, str] = {}
    listed = value.get("tools")
    if isinstance(listed, dict):
        for name, setting in listed.items():
            if isinstance(name, str) and 0 < len(name) <= MAX_TOOL_NAME and len(tools) < MAX_TOOL_POLICIES:
                tools[name] = _policy(setting)
    return operations, tools


@dataclass(frozen=True, init=False)
class ApprovalConfig:
    """What happens when the model calls a tool: ``off``, ``ask`` or ``allow``.

    One policy per operation class, plus optional per-tool overrides. The constructor and the
    JSON still accept the old booleans: ``True`` asks, ``False`` allows.
    """

    create: str
    read: str
    update: str
    delete: str
    tools: tuple[tuple[str, str], ...]

    def __init__(self, create: bool | str = True, read: bool | str = True,
                 update: bool | str = True, delete: bool | str = True, *,
                 query: bool | str | None = None, mutation: bool | str | None = None,
                 tools: Mapping[str, str] | None = None) -> None:
        if query is not None:
            read = query
        if mutation is not None:
            create = update = delete = mutation
        object.__setattr__(self, "create", _policy(create))
        object.__setattr__(self, "read", _policy(read))
        object.__setattr__(self, "update", _policy(update))
        object.__setattr__(self, "delete", _policy(delete))
        object.__setattr__(
            self, "tools", tuple(sorted((name, _policy(setting)) for name, setting in (tools or {}).items()))
        )

    @property
    def query(self) -> bool:
        return self.read != ALLOW

    @property
    def mutation(self) -> bool:
        return self.update != ALLOW

    # --- reading a config ---------------------------------------------------------------

    @classmethod
    def from_json(cls, raw: str | None) -> "ApprovalConfig":
        return cls.merged(raw)

    @classmethod
    def merged(cls, *scopes: "str | dict[str, Any] | None") -> "ApprovalConfig":
        """Fold scopes from the widest (workspace) to the narrowest (thread).

        A scope only changes what it sets, so a thread that sets one operation keeps the
        workspace's other settings. A scope that cannot be read is ignored.
        """
        operations = {operation: ASK for operation in OPERATIONS}
        tools: dict[str, str] = {}
        for scope in scopes:
            set_operations, set_tools = _explicit(scope)
            operations.update(set_operations)
            tools.update(set_tools)
        return cls(**operations, tools=tools)

    # --- asking -------------------------------------------------------------------------

    def policy_for_operation(self, operation: str) -> str:
        """The policy for a classified operation; an unknown one asks."""
        return getattr(self, operation) if operation in OPERATIONS else ASK

    def policy_for(self, tool_name: str) -> str:
        override = dict(self.tools).get(tool_name)
        if override is not None:
            return override
        if is_platform_read_tool(tool_name):
            return ALLOW  # these never need a decision, whatever the read policy says
        return self.policy_for_operation(classify_operation(tool_name))

    def requires(self, tool_name: str) -> bool:
        # Fails closed: a tool that is Off but still present asks instead of running.
        return self.policy_for(tool_name) != ALLOW

    def requires_operation(self, operation: str) -> bool:
        """Approval needed for an already-classified operation; unknown operations always ask."""
        return self.policy_for_operation(operation) != ALLOW

    def is_off(self, tool_name: str) -> bool:
        return self.policy_for(tool_name) == OFF

    def explicit_policy(self, tool_name: str) -> str | None:
        """The policy set for this tool by name, or None when only its operation class applies."""
        return dict(self.tools).get(tool_name)

    def apply_to(self, tools: list[Any]) -> list[Any]:
        """The tools the model may see, with per-tool policies applied.

        Off removes a tool. A tool set to Allow stops asking and one set to Ask starts asking,
        whichever family built it (several decide from the operation class alone and never see
        the tool name). A tool that forces approval is never relaxed.
        """
        kept = [tool for tool in tools if not self.is_off(tool.name)]
        for tool in kept:
            explicit = self.explicit_policy(tool.name)
            if explicit == ALLOW and can_remember(tool.name):
                tool.requires_approval = False
            elif explicit == ASK:
                tool.requires_approval = True
        return kept

    # --- changing a config --------------------------------------------------------------

    def with_tool(self, tool_name: str, policy: str) -> "ApprovalConfig":
        merged = dict(self.tools)
        merged[tool_name] = _policy(policy)
        return self._replace_tools(merged)

    def without_tool(self, tool_name: str) -> "ApprovalConfig":
        merged = dict(self.tools)
        merged.pop(tool_name, None)
        return self._replace_tools(merged)

    def _replace_tools(self, tools: Mapping[str, str]) -> "ApprovalConfig":
        return ApprovalConfig(self.create, self.read, self.update, self.delete, tools=tools)

    def remembered(self) -> dict[str, str]:
        """Tools the user chose to always allow."""
        return {name: setting for name, setting in self.tools if setting == ALLOW}

    def to_dict(self) -> dict[str, Any]:
        """The stored form. Booleans while no operation is Off, so older apps still read it."""
        operations = {operation: getattr(self, operation) for operation in OPERATIONS}
        legacy = all(setting != OFF for setting in operations.values())
        stored: dict[str, Any] = {
            operation: (setting == ASK) if legacy else setting
            for operation, setting in operations.items()
        }
        if self.tools:
            stored["tools"] = dict(self.tools)
        return stored

    def to_json(self) -> str:
        return json.dumps(self.to_dict(), sort_keys=True)
