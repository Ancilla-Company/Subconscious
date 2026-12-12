"""The background scheduler that fires agent triggers.

Modeled on ``SubconsciousWorker``: a single loop that wakes on the nearest due time (or when a
trigger is created/updated), fires every due ``schedule`` trigger, and drives ``loop`` triggers
by re-firing after each run finishes. ``external`` triggers carry no clock and are fired by
``fire_external`` from an internal event subscription.

``fire(trigger_uuid)`` is the single choke point for running a trigger; a future HTTP transport
can call it directly.
"""

from __future__ import annotations

import asyncio
import json
import logging
from datetime import datetime, timedelta, timezone
from typing import Any

from sqlalchemy import select

from subconscious_engine.services.trigger_runner import TriggerRunner
from subconscious_engine.services.trigger_schedule import next_fire
from subconscious_engine.storage.models import TriggerRecord, utc_now

_LOG = logging.getLogger(__name__)

IDLE_SLEEP_SECONDS = 60.0  # longest nap when nothing is scheduled
MIN_LOOP_COOLDOWN_SECONDS = 30  # floor so a loop cannot busy-spin


class TriggerWorker:
    def __init__(self, app: Any, *, poll_seconds: float = 5.0) -> None:
        self.app = app
        self.poll_seconds = poll_seconds
        self.runner = TriggerRunner(app)
        self._wake = asyncio.Event()
        self._running = False

    def notify_changed(self) -> None:
        """A trigger was created/updated/deleted: re-evaluate due times promptly."""
        self._wake.set()

    async def run(self) -> None:
        self._running = True
        while True:
            try:
                # _sleep_for reads the database, so it has to be awaited before it is a number.
                timeout = await self._sleep_for()
            except asyncio.CancelledError:
                raise
            except Exception:
                _LOG.exception("trigger_worker: could not work out the next due time; retrying")
                timeout = self.poll_seconds
            try:
                await asyncio.wait_for(self._wake.wait(), timeout=timeout)
            except asyncio.TimeoutError:
                pass
            except asyncio.CancelledError:
                raise
            self._wake.clear()
            try:
                await self._tick()
            except asyncio.CancelledError:
                raise
            except Exception:
                _LOG.exception("trigger_worker: handled error during tick; continuing")

    async def _sleep_for(self) -> float:
        async with self.app.state.database.session() as db:
            soonest = await db.scalar(select(TriggerRecord.next_fire_at).where(
                TriggerRecord.enabled.is_(True), TriggerRecord.kind == "schedule",
                TriggerRecord.next_fire_at.is_not(None)).order_by(TriggerRecord.next_fire_at).limit(1))
        if soonest is None:
            return IDLE_SLEEP_SECONDS
        delay = (_aware(soonest) - datetime.now(timezone.utc)).total_seconds()
        return max(0.0, min(IDLE_SLEEP_SECONDS, delay))

    async def _tick(self) -> None:
        now = datetime.now(timezone.utc)
        async with self.app.state.database.session() as db:
            rows = (await db.scalars(select(TriggerRecord).where(
                TriggerRecord.enabled.is_(True), TriggerRecord.kind == "schedule",
                TriggerRecord.next_fire_at.is_not(None)))).all()
            uuids = [row.uuid for row in rows if _aware(row.next_fire_at) <= now]
        for uuid in uuids:
            await self.fire(uuid)

    async def fire(self, trigger_uuid: str) -> tuple[str, str | None]:
        """Run one trigger now, then schedule its next run (schedule) or loop again (loop)."""
        async with self.app.state.database.session() as db:
            trigger = await db.scalar(select(TriggerRecord).where(TriggerRecord.uuid == trigger_uuid))
            if trigger is None or not trigger.enabled:
                return "failed", "Trigger not found or disabled."
            snapshot = _snapshot(trigger)

        outcome, error = await self.runner.run(snapshot)

        async with self.app.state.database.session() as db:
            trigger = await db.scalar(select(TriggerRecord).where(TriggerRecord.uuid == trigger_uuid))
            if trigger is not None:
                trigger.last_fired_at = utc_now()
                trigger.last_status = outcome
                trigger.next_fire_at = self._reschedule(trigger, outcome)
                await db.commit()
        self._wake.set()
        return outcome, error

    async def fire_external(self, trigger_uuid: str) -> tuple[str, str | None]:
        """Entry point for an ``external``-kind trigger fired by an internal event."""
        return await self.fire(trigger_uuid)

    def _reschedule(self, trigger: TriggerRecord, outcome: str):
        if not trigger.enabled:
            return None
        if trigger.kind == "schedule":
            return next_fire(trigger.spec)
        if trigger.kind == "loop":
            return self._loop_next(trigger)
        return None

    def _loop_next(self, trigger: TriggerRecord):
        """A loop re-fires after each run unless it hit its iteration ceiling."""
        spec = _parse(trigger.spec)
        max_iterations = spec.get("max_iterations")
        if isinstance(max_iterations, int) and max_iterations > 0:
            spec["_iterations"] = int(spec.get("_iterations", 0)) + 1
            if spec["_iterations"] >= max_iterations:
                trigger.enabled = False
                trigger.spec = json.dumps(spec)
                return None
            trigger.spec = json.dumps(spec)
        cooldown = spec.get("cooldown_seconds", MIN_LOOP_COOLDOWN_SECONDS)
        if not isinstance(cooldown, (int, float)) or cooldown < MIN_LOOP_COOLDOWN_SECONDS:
            cooldown = MIN_LOOP_COOLDOWN_SECONDS
        return datetime.now(timezone.utc) + timedelta(seconds=float(cooldown))

    async def prime(self) -> int:
        """On startup, recompute due times for enabled schedule/loop triggers."""
        count = 0
        async with self.app.state.database.session() as db:
            rows = (await db.scalars(select(TriggerRecord).where(TriggerRecord.enabled.is_(True)))).all()
            for row in rows:
                if row.kind == "schedule":
                    row.next_fire_at = next_fire(row.spec)
                    count += 1
                elif row.kind == "loop" and row.next_fire_at is None:
                    row.next_fire_at = self._loop_next(row)
                    count += 1
            await db.commit()
        self._wake.set()
        return count


class _TriggerSnapshot:
    """A detached copy of the fields the runner needs (the ORM row is session-bound)."""

    __slots__ = ("uuid", "agent_uuid", "workspace_uuid", "thread_uuid", "name", "kind",
                 "spec", "prompt")

    def __init__(self, row: TriggerRecord) -> None:
        self.uuid = row.uuid
        self.agent_uuid = row.agent_uuid
        self.workspace_uuid = row.workspace_uuid
        self.thread_uuid = row.thread_uuid
        self.name = row.name
        self.kind = row.kind
        self.spec = row.spec
        self.prompt = row.prompt


def _snapshot(row: TriggerRecord) -> _TriggerSnapshot:
    return _TriggerSnapshot(row)


def _aware(moment: datetime) -> datetime:
    """A stored datetime read back from SQLite is naive; treat it as UTC."""
    return moment if moment.tzinfo is not None else moment.replace(tzinfo=timezone.utc)


def _parse(raw: str | None) -> dict[str, Any]:
    if not raw:
        return {}
    try:
        value = json.loads(raw)
    except (TypeError, ValueError):
        return {}
    return value if isinstance(value, dict) else {}
