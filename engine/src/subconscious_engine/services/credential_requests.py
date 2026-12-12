"""Asking the user for a credential without the assistant ever seeing it.

``request_connection_credential`` (a chat tool) registers a *pending request* here and tells every
client (the chat turn that asked, the event bus, all connected UIs) to show a form: a masked field
for an API key/token, or username + password for basic auth. The user's UI sends the value straight
to ``POST /api/v1/credentials/{id}/submit``, which stores it in the encrypted store. The waiting
tool call only learns *whether* it was stored; the secret is never in a frame, a tool argument,
a tool result, a log line or the conversation.

The flow mirrors ``services.oauth.OAuthBroker`` (frames ``credential.request`` and
``credential.resolved``; a request is single use and expires after ``PENDING_TIMEOUT_SECONDS``).
"""

from __future__ import annotations

import asyncio
import logging
import time
from collections.abc import Awaitable, Callable
from dataclasses import dataclass
from typing import Any
from uuid import uuid4

from subconscious_engine.connection_log import connection_event, connection_problem

_LOG = logging.getLogger(__name__)

PENDING_TIMEOUT_SECONDS = 600.0
REQUEST_FRAME = "credential.request"
RESOLVED_FRAME = "credential.resolved"

Listener = Callable[[str, dict[str, Any]], Awaitable[None]]
Store = Callable[[str, str, str | None], Awaitable[Any]]


class CredentialRequestError(ValueError):
    """The submission cannot be accepted (unknown/expired request, empty value, bad connection)."""


@dataclass(slots=True)
class PendingCredential:
    request_id: str
    connection_uuid: str
    label: str
    auth_kind: str
    needs_username: bool
    website: str | None
    logo_url: str | None
    created_at: float
    expires_at: float
    future: asyncio.Future[str]
    status: str = "pending"

    def to_json(self, *, now: float) -> dict[str, Any]:
        """Wire form (``GET /credentials/pending`` and the ``credential.request`` frame): no secrets."""
        return {"requestId": self.request_id, "connectionId": self.connection_uuid, "connectionName": self.label,
                "authKind": self.auth_kind, "needsUsername": self.needs_username, "website": self.website,
                "logoUrl": self.logo_url, "expiresIn": max(0, int(self.expires_at - now))}


class CredentialBroker:
    """Tracks pending credential requests and tells listeners about them."""

    def __init__(self, *, event_bus: Any = None, client_registry: Any = None,
                 timeout: float = PENDING_TIMEOUT_SECONDS, clock: Callable[[], float] = time.time) -> None:
        self.event_bus = event_bus
        self.client_registry = client_registry
        self.timeout = timeout
        self._clock = clock
        self._pending: dict[str, PendingCredential] = {}
        self._listeners: dict[str, tuple[Listener, str | None]] = {}

    # --- listeners ---------------------------------------------------------------------------
    def attach(self, turn_id: str, notify: Listener, client_id: str | None = None) -> None:
        self._listeners[turn_id] = (notify, client_id)

    def detach(self, turn_id: str) -> None:
        self._listeners.pop(turn_id, None)

    async def _emit(self, frame_type: str, data: dict[str, Any]) -> None:
        listeners = list(self._listeners.values())
        for notify, _ in listeners:
            try:
                await notify(frame_type, dict(data))
            except Exception:
                _LOG.warning("services.credential_requests.CredentialBroker._emit: a listener failed for %s",
                             frame_type, exc_info=True)
        excluded = {client for _, client in listeners if client}
        if self.event_bus is not None:
            try:
                await self.event_bus.publish(frame_type, dict(data))
            except Exception:
                _LOG.warning("services.credential_requests.CredentialBroker._emit: event bus failed", exc_info=True)
        if self.client_registry is not None:
            try:
                await self.client_registry.broadcast(frame_type, dict(data), exclude_client_ids=excluded)
            except Exception:
                _LOG.warning("services.credential_requests.CredentialBroker._emit: broadcast failed", exc_info=True)

    # --- lifecycle ---------------------------------------------------------------------------
    def frame_payload(self, pending: PendingCredential) -> dict[str, Any]:
        """Snake-case frame data, like ``oauth.request``."""
        data = pending.to_json(now=self._clock())
        return {"request_id": data["requestId"], "connection_id": data["connectionId"],
                "connection_name": data["connectionName"], "auth_kind": data["authKind"],
                "needs_username": data["needsUsername"], "website": data["website"],
                "logo_url": data["logoUrl"], "expires_in": data["expiresIn"]}

    async def request(self, *, connection_uuid: str, label: str, auth_kind: str, website: str | None = None,
                      logo_url: str | None = None) -> PendingCredential:
        """Ask the user for ``connection_uuid``'s credential; one open request per connection."""
        await self._expire_overdue()
        existing = self.pending_for_connection(connection_uuid)
        if existing is not None:
            await self._finish(existing, "cancelled")  # a new ask replaces a stale one
        now = self._clock()
        pending = PendingCredential(
            request_id=uuid4().hex, connection_uuid=connection_uuid, label=label, auth_kind=auth_kind,
            needs_username=auth_kind == "basic", website=website, logo_url=logo_url, created_at=now,
            expires_at=now + self.timeout, future=asyncio.get_running_loop().create_future())
        self._pending[pending.request_id] = pending
        connection_event("credential.requested", request_id=pending.request_id, uuid=connection_uuid, alias=label)
        await self._emit(REQUEST_FRAME, self.frame_payload(pending))
        return pending

    async def _finish(self, pending: PendingCredential, status: str) -> None:
        if pending.status != "pending":
            return
        pending.status = status
        self._pending.pop(pending.request_id, None)
        if not pending.future.done():
            pending.future.set_result(status)
        fields = {"request_id": pending.request_id, "uuid": pending.connection_uuid, "alias": pending.label}
        if status == "stored":
            connection_event("credential.stored", **fields)
        else:
            connection_problem("credential.not_stored", reason=status, **fields)
        await self._emit(RESOLVED_FRAME, {"request_id": pending.request_id,
                                          "connection_id": pending.connection_uuid, "status": status})

    async def _expire_overdue(self) -> None:
        now = self._clock()
        for pending in list(self._pending.values()):
            if pending.expires_at <= now:
                await self._finish(pending, "expired")

    async def list_pending(self) -> list[PendingCredential]:
        await self._expire_overdue()
        return sorted(self._pending.values(), key=lambda item: item.created_at)

    async def pending_json(self) -> list[dict[str, Any]]:
        """The open requests in wire form (no secrets), for ``GET /api/v1/credentials/pending``."""
        now = self._clock()
        return [item.to_json(now=now) for item in await self.list_pending()]

    def pending_for_connection(self, connection_uuid: str) -> PendingCredential | None:
        return next((item for item in self._pending.values() if item.connection_uuid == connection_uuid), None)

    async def submit(self, request_id: str, secret: str, username: str | None, store: Store) -> PendingCredential:
        """Store the value the user typed (``store`` validates and encrypts it) and finish the request."""
        await self._expire_overdue()
        pending = self._pending.get(request_id)
        if pending is None:
            raise KeyError(request_id)
        if not (secret or "").strip():
            raise CredentialRequestError("Enter the value to store.")
        if pending.needs_username and not (username or "").strip():
            raise CredentialRequestError("Enter the username.")
        try:
            await store(pending.connection_uuid, secret, username)
        except ValueError as problem:  # ConnectionProblem: the connection changed or is not a credential kind
            _LOG.info("services.credential_requests.submit: not stored: %s", problem)
            raise CredentialRequestError(str(problem)) from problem
        await self._finish(pending, "stored")
        return pending

    async def cancel(self, request_id: str) -> bool:
        pending = self._pending.get(request_id)
        if pending is None:
            return False
        await self._finish(pending, "cancelled")
        return True

    async def cancel_for_connection(self, connection_uuid: str) -> None:
        for pending in [p for p in self._pending.values() if p.connection_uuid == connection_uuid]:
            await self._finish(pending, "cancelled")

    async def wait(self, pending: PendingCredential) -> str:
        """The outcome: ``stored``, ``cancelled`` or ``expired``."""
        remaining = max(0.0, pending.expires_at - self._clock())
        try:
            return await asyncio.wait_for(asyncio.shield(pending.future), remaining)
        except asyncio.TimeoutError:
            _LOG.info("services.credential_requests.wait: request %s expired unanswered", pending.request_id)
            await self._finish(pending, "expired")
            return "expired"
        except asyncio.CancelledError:
            await self._finish(pending, "cancelled")  # the turn was stopped: remove the form everywhere
            raise
