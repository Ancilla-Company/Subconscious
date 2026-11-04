"""Compute the next fire time for a schedule trigger.

Three schedule modes, all in UTC:

* ``interval``  — ``{"mode": "interval", "seconds": N}``: every N seconds from now.
* ``at``        — ``{"mode": "at", "iso": "...", "repeat": "none|daily|weekly"}``: a specific
  instant, optionally repeating daily/weekly.
* ``cron``      — ``{"mode": "cron", "expr": "m h dom mon dow"}``: standard 5-field cron with
  ``*``, ``*/step``, comma lists and ``a-b`` ranges. Minute resolution.

A ``spec`` the engine cannot read yields ``None`` (the trigger never auto-fires), which the
caller treats as "disabled until fixed" rather than crashing the scheduler.
"""

from __future__ import annotations

import json
from datetime import datetime, timedelta, timezone
from typing import Any

MIN_INTERVAL_SECONDS = 30  # floor, so a misconfigured interval can't hammer the engine


def _parse(spec: str | dict[str, Any] | None) -> dict[str, Any]:
    if isinstance(spec, dict):
        return spec
    if not spec:
        return {}
    try:
        value = json.loads(spec)
    except (TypeError, ValueError):
        return {}
    return value if isinstance(value, dict) else {}


def next_fire(spec: str | dict[str, Any] | None, *, after: datetime | None = None) -> datetime | None:
    """The next UTC fire time strictly after ``after`` (default now), or ``None``."""
    now = (after or datetime.now(timezone.utc)).astimezone(timezone.utc)
    data = _parse(spec)
    mode = data.get("mode")
    if mode == "interval":
        seconds = data.get("seconds")
        if not isinstance(seconds, (int, float)) or seconds <= 0:
            return None
        return now + timedelta(seconds=max(MIN_INTERVAL_SECONDS, float(seconds)))
    if mode == "at":
        return _next_at(data, now)
    if mode == "cron":
        return _next_cron(data.get("expr"), now)
    return None


def _next_at(data: dict[str, Any], now: datetime) -> datetime | None:
    iso = data.get("iso")
    if not isinstance(iso, str):
        return None
    try:
        moment = datetime.fromisoformat(iso)
    except ValueError:
        return None
    if moment.tzinfo is None:
        moment = moment.replace(tzinfo=timezone.utc)
    moment = moment.astimezone(timezone.utc)
    repeat = (data.get("repeat") or "none").casefold()
    if moment > now:
        return moment
    if repeat == "daily":
        step = timedelta(days=1)
    elif repeat == "weekly":
        step = timedelta(weeks=1)
    else:
        return None  # a one-shot in the past never fires again
    # Advance to the first occurrence after now.
    ahead = moment
    # Jump most of the way in one step to avoid looping over a long gap.
    gap = now - moment
    ahead = ahead + step * (gap // step)
    while ahead <= now:
        ahead += step
    return ahead


def _field(token: str, low: int, high: int) -> set[int] | None:
    """Expand one cron field into the set of matching values, or ``None`` on a parse error."""
    values: set[int] = set()
    for part in token.split(","):
        step = 1
        body = part
        if "/" in part:
            body, _, step_text = part.partition("/")
            if not step_text.isdigit() or int(step_text) <= 0:
                return None
            step = int(step_text)
        if body in ("*", ""):
            start, end = low, high
        elif "-" in body:
            a, _, b = body.partition("-")
            if not (a.isdigit() and b.isdigit()):
                return None
            start, end = int(a), int(b)
        elif body.isdigit():
            start = end = int(body)
        else:
            return None
        if start < low or end > high or start > end:
            return None
        values.update(range(start, end + 1, step))
    return values or None


def _next_cron(expr: Any, now: datetime) -> datetime | None:
    if not isinstance(expr, str) or len(expr.split()) != 5:
        return None
    minute_f, hour_f, dom_f, mon_f, dow_f = expr.split()
    minutes = _field(minute_f, 0, 59)
    hours = _field(hour_f, 0, 23)
    doms = _field(dom_f, 1, 31)
    months = _field(mon_f, 1, 12)
    dows = _field(dow_f, 0, 6)  # 0 = Sunday
    if None in (minutes, hours, doms, months, dows):
        return None
    dom_restricted = dom_f != "*"
    dow_restricted = dow_f != "*"
    # Start at the next whole minute.
    candidate = (now + timedelta(minutes=1)).replace(second=0, microsecond=0)
    # Bound the search to ~4 years so an impossible expression (e.g. Feb 30) terminates.
    limit = candidate + timedelta(days=366 * 4)
    while candidate <= limit:
        if candidate.month not in months:  # type: ignore[operator]
            candidate = _advance_month(candidate)
            continue
        dom_ok = candidate.day in doms  # type: ignore[operator]
        dow_ok = ((candidate.weekday() + 1) % 7) in dows  # type: ignore[operator]
        # Standard cron: when both day-of-month and day-of-week are restricted, either matches.
        day_match = (dom_ok and dow_ok) if (dom_restricted and dow_restricted) else (
            dom_ok if dom_restricted else dow_ok if dow_restricted else True)
        if not day_match:
            candidate = (candidate + timedelta(days=1)).replace(hour=0, minute=0)
            continue
        if candidate.hour not in hours:  # type: ignore[operator]
            candidate = (candidate + timedelta(hours=1)).replace(minute=0)
            continue
        if candidate.minute not in minutes:  # type: ignore[operator]
            candidate = candidate + timedelta(minutes=1)
            continue
        return candidate
    return None


def _advance_month(moment: datetime) -> datetime:
    year, month = moment.year + (moment.month // 12), (moment.month % 12) + 1
    return moment.replace(year=year, month=month, day=1, hour=0, minute=0, second=0, microsecond=0)
