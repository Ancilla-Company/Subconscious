"""Wire contracts for settings, files, tools, and RAG."""

from datetime import datetime
from typing import Any

from pydantic import Field

from .schemas import WireModel


class AppStateSettingDto(WireModel):
    key: str
    value: str
    tag: str | None = None
    client: str | None = None


class WorkspaceFileEntryDto(WireModel):
    name: str
    relative_path: str
    is_directory: bool


class WorkspaceFileContentDto(WireModel):
    content: str
    # SHA-256 (hex) of the exact bytes on disk, including any byte-order mark.
    # Clients echo it back as ``expectedVersion`` to detect concurrent changes.
    version: str


class WorkspaceFileVersionDto(WireModel):
    version: str
    size: int


class WriteWorkspaceFileRequest(WireModel):
    content: str | None = None
    # When present, the write only succeeds if the file on disk still has this
    # version. Omit it for an unconditional overwrite.
    expected_version: str | None = None


class CopyWorkspaceFileRequest(WireModel):
    source_root_index: int
    source_path: str
    destination_root_index: int
    destination_path: str


class MoveWorkspaceFileRequest(WireModel):
    source_root_index: int
    source_path: str
    destination_root_index: int
    destination_path: str
    # Rename: the entry keeps its place but takes this name.
    new_name: str | None = None


class ToolRegistryDto(WireModel):
    id: int
    uuid: str
    name: str
    alias: str | None = None
    description: str | None = None
    tool_type: str
    script_path: str | None = None
    script_language: str | None = None
    endpoint_url: str | None = None
    auth_type: str | None = None
    has_auth_config: bool = False
    command: str | None = None
    args: list[str] | None = None
    # Plain text by design: secrets belong in the encrypted api_key headers (HTTP MCP).
    env: dict[str, str] | None = None
    cwd: str | None = None
    # mcp only: "http" when endpointUrl is set, "stdio" when command is set.
    transport: str | None = None
    # acp only: "read_only" or "allow_all" (how the agent's own permission requests are answered).
    permissions: str | None = None
    # authType == "oauth" only: non-secret client settings and whether tokens are stored.
    oauth_client_id: str | None = None
    oauth_scopes: str | None = None
    oauth_connected: bool | None = None
    status: str
    created_at: datetime
    updated_at: datetime


class ToolTestEntryDto(WireModel):
    name: str
    description: str = ""
    operation: str


class ToolTestResultDto(WireModel):
    ok: bool
    tools: list[ToolTestEntryDto] = Field(default_factory=list)
    error: str | None = None
    needs_auth: bool = False


class SkillDto(WireModel):
    uuid: str
    name: str
    alias: str | None = None
    description: str | None = None
    source_type: str
    source: str | None = None
    instructions: str | None = None
    enabled: bool = True
    valid: bool = True
    error: str | None = None
    created_at: datetime
    updated_at: datetime


class UpsertSkillRequest(WireModel):
    name: str | None = None
    alias: str | None = None
    description: str | None = None
    source_type: str = "folder"
    source: str | None = None
    instructions: str | None = None
    enabled: bool = True


class PluginDto(WireModel):
    uuid: str
    plugin_id: str
    name: str
    version: str | None = None
    description: str | None = None
    source_type: str
    source: str | None = None
    icon: str | None = None
    views: dict[str, str] = Field(default_factory=dict)
    capabilities: dict[str, Any] = Field(default_factory=dict)
    enabled: bool = True
    valid: bool = True
    error: str | None = None
    created_at: datetime
    updated_at: datetime


class UpsertPluginRequest(WireModel):
    # Exactly one of the source inputs is set, matching source_type:
    #   folder -> source (a local directory path)
    #   zip    -> source_base64 (the uploaded .zip bytes, base64)
    #   url    -> source (an https URL to a .zip)
    source_type: str = "folder"
    source: str | None = None
    source_base64: str | None = None
    enabled: bool = True


class AgentDto(WireModel):
    uuid: str
    name: str
    description: str | None = None
    instructions: str | None = None
    default_model_id: str | None = None
    # JSON objects in the thread/workspace formats; null inherits the workspace's.
    tools_config: str | None = None
    approval_config: str | None = None
    # The agent's own workflow graph (GraphSchema JSON); null runs the default graph.
    graph_config: str | None = None
    # JSON list of skill names the agent works with; null inherits the selection.
    skills_config: str | None = None
    # Directory allowlist for the agent's RAG/knowledge-graph access (narrows the workspace's);
    # null means no restriction of its own.
    rag_scopes: str | None = None
    # Null: account-wide.
    workspace_uuid: str | None = None
    enabled: bool = True
    created_at: datetime
    updated_at: datetime


class UpsertAgentRequest(WireModel):
    """Create or change an agent. On change only the fields present in the body are applied
    (send ``null`` to clear one); ``name`` is required to create."""

    name: str | None = None
    description: str | None = None
    instructions: str | None = None
    default_model_id: str | None = None
    tools_config: str | None = None
    approval_config: str | None = None
    graph_config: str | None = None
    skills_config: str | None = None
    rag_scopes: str | None = None
    workspace_uuid: str | None = None
    enabled: bool | None = None


class TriggerDto(WireModel):
    """An automation that runs an agent unattended."""

    uuid: str
    agent_uuid: str
    workspace_uuid: str | None = None
    thread_uuid: str | None = None
    name: str | None = None
    # "schedule" | "loop" | "external".
    kind: str
    # JSON object; shape depends on ``kind`` (see services.trigger_schedule / trigger_definitions).
    spec: str
    prompt: str
    enabled: bool
    next_fire_at: datetime | None = None
    last_fired_at: datetime | None = None
    last_status: str | None = None
    created_at: datetime
    updated_at: datetime


class UpsertTriggerRequest(WireModel):
    """Create or change a trigger. On change only fields present in the body are applied.
    ``kind`` and ``prompt`` are required to create."""

    name: str | None = None
    kind: str | None = None
    spec: str | None = None
    prompt: str | None = None
    workspace_uuid: str | None = None
    thread_uuid: str | None = None
    enabled: bool | None = None


class UpsertToolRegistryRequest(WireModel):
    name: str | None = None
    alias: str | None = None
    description: str | None = None
    tool_type: str | None = None
    script_path: str | None = None
    script_language: str | None = None
    endpoint_url: str | None = None
    auth_type: str | None = None
    auth_config_json: str | None = None
    clear_auth_config: bool = False
    command: str | None = None
    args: list[str] | None = None
    env: dict[str, str] | None = None
    cwd: str | None = None
    status: str | None = None
    permissions: str | None = None
    # authType == "oauth": a pre-registered client (skips dynamic client registration).
    oauth_client_id: str | None = None
    # Write-only; stored encrypted and never returned.
    oauth_client_secret: str | None = None
    clear_oauth_client_secret: bool = False
    # Space separated scopes to request (optional; the server's metadata is used otherwise).
    oauth_scopes: str | None = None


class RagSearchRequest(WireModel):
    """Search the file tree and indexed content. ``mode`` is kept for compatibility; every
    mode is BM25. ``root_index``/``directory``/``extensions`` only narrow what the workspace's
    directory scope already allows; they can never widen it."""

    query: str = Field(min_length=1)
    mode: str = "bm25"
    limit: int = Field(default=8, ge=1, le=50)
    root_index: int | None = Field(default=None, ge=0)
    directory: str | None = None
    extensions: list[str] | None = Field(default=None, max_length=20)
    include_unindexed: bool = True


class RagGraphRequest(WireModel):
    """Search the stored knowledge graph (file tree and its relationships)."""

    query: str = Field(min_length=1)
    root_index: int | None = Field(default=None, ge=0)
    directory: str | None = None
    depth: int = Field(default=2, ge=0, le=4)
    limit: int = Field(default=20, ge=1, le=100)


class RagIndexFilesRequest(WireModel):
    """Deep-index specific files now instead of waiting for demand to promote them."""

    root_index: int = Field(ge=0)
    paths: list[str] = Field(min_length=1, max_length=50)


class RagInspectRequest(WireModel):
    """Read one workspace file's text (sensitive files are never read)."""

    root_index: int = Field(ge=0)
    path: str = Field(min_length=1)
    offset: int = Field(default=0, ge=0)
    max_chars: int = Field(default=40_000, ge=1, le=200_000)


class RagIndexResponse(WireModel):
    roots: list[dict[str, Any]]


class BuiltinToolCatalogEntryDto(WireModel):
    name: str
    doc: str
    operation: str


class ToolCatalogDto(WireModel):
    builtin: dict[str, list[BuiltinToolCatalogEntryDto]]
    configured: list[ToolRegistryDto]
