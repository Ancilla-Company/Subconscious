"""Pydantic REST contracts matching the .NET DTOs."""

from datetime import datetime
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field, field_validator
from pydantic.alias_generators import to_camel

from subconscious_engine.rag.scope import validate_scope_json


class WireModel(BaseModel):
    model_config = ConfigDict(alias_generator=to_camel, populate_by_name=True, serialize_by_alias=True)


class WorkspaceDto(WireModel):
    id: int
    uuid: str
    name: str
    description: str | None = None
    default_model_id: str | None = None
    tools_config: str | None = None
    directories: str | None = None
    approval_config: str | None = None
    rag_config: str | None = None
    # Directory allowlist for RAG/knowledge-graph access, e.g.
    # {"roots": {"0": ["business/marketing"]}}; null means no restriction.
    rag_scopes: str | None = None
    created_at: datetime
    updated_at: datetime


class CreateWorkspaceRequest(WireModel):
    name: str = Field(min_length=1)
    description: str | None = None
    default_model_id: str | None = None
    tools_config: str | None = None
    directories: str | None = None
    approval_config: str | None = None
    rag_config: str | None = None
    rag_scopes: str | None = None

    @field_validator("rag_scopes")
    @classmethod
    def _check_scope(cls, value: str | None) -> str | None:
        return validate_scope_json(value)


class ThreadDto(WireModel):
    id: int
    uuid: str
    workspace_uuid: str
    title: str | None = None
    description: str | None = None
    default_model_id: str | None = None
    tools_config: str | None = None
    approval_config: str | None = None
    # Directory allowlist for this thread; it can only narrow the workspace's and agent's.
    rag_scopes: str | None = None
    # Set when the thread is a conversation with an agent; null for a human thread.
    agent_uuid: str | None = None
    created_at: datetime
    updated_at: datetime


class CreateThreadRequest(WireModel):
    workspace_uuid: str
    title: str | None = None
    description: str | None = None
    default_model_id: str | None = None
    tools_config: str | None = None
    approval_config: str | None = None
    rag_scopes: str | None = None
    # Bind the new thread to an agent, so chatting in it runs that agent.
    agent_uuid: str | None = None

    @field_validator("rag_scopes")
    @classmethod
    def _check_scope(cls, value: str | None) -> str | None:
        return validate_scope_json(value)


class UpdateThreadRequest(WireModel):
    title: str | None = None
    description: str | None = None
    default_model_id: str | None = None
    tools_config: str | None = None
    approval_config: str | None = None
    rag_scopes: str | None = None

    @field_validator("rag_scopes")
    @classmethod
    def _check_scope(cls, value: str | None) -> str | None:
        return validate_scope_json(value)


class AttachmentDto(WireModel):
    """A file kept with a message; the bytes come from ``GET /api/v1/media/{id}``."""

    id: str
    name: str
    media_type: str
    kind: Literal["text", "document", "image", "audio", "video"]
    size: int
    duration_ms: int | None = None
    transcript: str | None = None


class MessageDto(WireModel):
    uuid: str
    thread_uuid: str
    role: Literal["user", "assistant", "system", "tool"]
    content: str
    created_at: datetime
    attachments: list[AttachmentDto] = Field(default_factory=list)
    # Per-turn telemetry for the final assistant answer; None on other rows and on messages
    # stored before the telemetry migration.
    elapsed_ms: int | None = None
    input_tokens: int | None = None
    output_tokens: int | None = None
    total_tokens: int | None = None


class SendMessageRequest(WireModel):
    thread_uuid: str
    role: Literal["user", "assistant", "system", "tool"]
    content: str
