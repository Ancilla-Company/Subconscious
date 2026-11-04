"""Next-fire computation for schedule triggers."""

from datetime import datetime, timezone

from subconscious_engine.services.trigger_schedule import MIN_INTERVAL_SECONDS, next_fire


def _utc(y, mo, d, h, mi):
    return datetime(y, mo, d, h, mi, tzinfo=timezone.utc)


def test_interval_adds_seconds_with_a_floor() -> None:
    now = _utc(2026, 11, 4, 9, 0)
    result = next_fire({"mode": "interval", "seconds": 5400}, after=now)
    assert result == _utc(2026, 11, 4, 10, 30)
    # Below the floor is clamped up, never allowed to busy-spin.
    floored = next_fire({"mode": "interval", "seconds": 1}, after=now)
    assert (floored - now).total_seconds() == MIN_INTERVAL_SECONDS


def test_interval_rejects_nonpositive() -> None:
    assert next_fire({"mode": "interval", "seconds": 0}) is None
    assert next_fire({"mode": "interval", "seconds": -5}) is None


def test_at_one_shot_in_future_and_past() -> None:
    now = _utc(2026, 11, 4, 9, 0)
    future = next_fire({"mode": "at", "iso": "2026-11-05T09:00:00+00:00"}, after=now)
    assert future == _utc(2026, 11, 5, 9, 0)
    # A one-shot already past never fires again.
    assert next_fire({"mode": "at", "iso": "2026-11-01T09:00:00+00:00"}, after=now) is None


def test_at_daily_repeat_advances_past_now() -> None:
    now = _utc(2026, 11, 4, 9, 30)
    result = next_fire(
        {"mode": "at", "iso": "2026-11-01T09:00:00+00:00", "repeat": "daily"}, after=now)
    # The 09:00 slot today is already past at 09:30, so the next is tomorrow 09:00.
    assert result == _utc(2026, 11, 5, 9, 0)


def test_cron_every_90_minutes_style_interval_field() -> None:
    now = _utc(2026, 11, 4, 9, 5)
    # Every 30 minutes past the hour (0 and 30): next after 09:05 is 09:30.
    result = next_fire({"mode": "cron", "expr": "0,30 * * * *"}, after=now)
    assert result == _utc(2026, 11, 4, 9, 30)


def test_cron_specific_daily_time() -> None:
    now = _utc(2026, 11, 4, 9, 5)
    result = next_fire({"mode": "cron", "expr": "0 9 * * *"}, after=now)
    # 09:00 today is past, so tomorrow 09:00.
    assert result == _utc(2026, 11, 5, 9, 0)


def test_cron_day_of_week_monday() -> None:
    # 2026-11-04 is a Wednesday; next Monday is 2026-11-09.
    now = _utc(2026, 11, 4, 9, 5)
    result = next_fire({"mode": "cron", "expr": "0 8 * * 1"}, after=now)
    assert result == _utc(2026, 11, 9, 8, 0)


def test_cron_step_minutes() -> None:
    now = _utc(2026, 11, 4, 9, 7)
    result = next_fire({"mode": "cron", "expr": "*/15 * * * *"}, after=now)
    assert result == _utc(2026, 11, 4, 9, 15)


def test_unreadable_or_unknown_spec_yields_none() -> None:
    assert next_fire(None) is None
    assert next_fire("not json") is None
    assert next_fire({"mode": "nope"}) is None
    assert next_fire({"mode": "cron", "expr": "bad"}) is None
    assert next_fire({"mode": "cron", "expr": "0 9 * *"}) is None  # too few fields
