"""Loop/schedule rescheduling logic in the trigger worker (pure, no DB)."""

import json
from datetime import datetime, timezone

from subconscious_engine.services.trigger_worker import (
    MIN_LOOP_COOLDOWN_SECONDS, TriggerWorker,
)
from subconscious_engine.storage.models import TriggerRecord


def _worker() -> TriggerWorker:
    # The reschedule helpers never touch app.state, so a bare object is enough.
    return TriggerWorker.__new__(TriggerWorker)


def _loop(spec: dict) -> TriggerRecord:
    return TriggerRecord(uuid="t1", agent_uuid="a1", kind="loop",
                         spec=json.dumps(spec), prompt="go", enabled=True)


def test_schedule_reschedule_uses_next_fire() -> None:
    row = TriggerRecord(uuid="t1", agent_uuid="a1", kind="schedule",
                        spec=json.dumps({"mode": "interval", "seconds": 3600}),
                        prompt="go", enabled=True)
    nxt = _worker()._reschedule(row, "done")
    assert nxt is not None and nxt > datetime.now(timezone.utc)


def test_loop_cooldown_is_floored() -> None:
    row = _loop({"cooldown_seconds": 1})
    nxt = _worker()._loop_next(row)
    delay = (nxt - datetime.now(timezone.utc)).total_seconds()
    assert delay >= MIN_LOOP_COOLDOWN_SECONDS - 1


def test_loop_disables_itself_at_max_iterations() -> None:
    worker = _worker()
    row = _loop({"max_iterations": 2})
    # First completion: still under the ceiling, keeps going.
    first = worker._loop_next(row)
    assert first is not None and row.enabled is True
    # Second completion reaches the ceiling: the loop turns itself off.
    second = worker._loop_next(row)
    assert second is None and row.enabled is False
    assert json.loads(row.spec)["_iterations"] == 2


def test_disabled_trigger_never_reschedules() -> None:
    row = _loop({"max_iterations": 5})
    row.enabled = False
    assert _worker()._reschedule(row, "done") is None
