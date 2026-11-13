"""A tool that reports its own failure as a result must show as a failed call, not a completed one."""

import asyncio

from pydantic_ai.messages import FunctionToolResultEvent, ToolReturnPart

from subconscious_engine.agents import _ToolCallReporter


def run(coro):
    return asyncio.run(coro)


def _result(content):
    return FunctionToolResultEvent(
        result=ToolReturnPart(tool_name="browser__search", content=content, tool_call_id="c1"))


async def _report(content):
    events = []

    async def sink(event):
        events.append(event)

    await _ToolCallReporter(sink).stream_event(_result(content))
    return events


def test_an_error_result_marks_the_call_failed_with_its_reason():
    events = run(_report({"status": "error", "error": "Grant access to https://example.com"}))
    assert [e["status"] for e in events] == ["failed"]
    assert events[0]["error"] == "Grant access to https://example.com"


def test_an_error_result_without_a_reason_still_fails_the_call():
    events = run(_report({"status": "error"}))
    assert events[0]["status"] == "failed"
    assert events[0]["error"]


def test_ordinary_results_still_complete():
    for content in ({"status": "success", "path": "a.txt"}, {"text": "hello"}, "plain text"):
        events = run(_report(content))
        assert [e["status"] for e in events] == ["completed"], content


# --- general tool hardening -------------------------------------------------------------

import pytest
from pydantic_ai import ModelRetry
from pydantic_ai.messages import FunctionToolCallEvent, ToolCallPart

from subconscious_engine.tools.registry import _harden


def test_harden_turns_a_sync_raise_into_an_error_result():
    def boom():
        raise RuntimeError("disk on fire")

    out = _harden("boom", boom)()
    assert out == {"status": "error", "error": "disk on fire"}


def test_harden_turns_an_async_raise_into_an_error_result():
    async def boom():
        raise ValueError("nope")

    out = run(_harden("boom", boom)())
    assert out == {"status": "error", "error": "nope"}


def test_harden_uses_the_class_name_when_the_message_is_empty():
    def boom():
        raise RuntimeError()

    assert _harden("boom", boom)() == {"status": "error", "error": "RuntimeError"}


def test_harden_passes_a_successful_result_through_untouched():
    def ok(value):
        return {"value": value}

    assert run_sync(_harden("ok", ok), 7) == {"value": 7}


def run_sync(fn, *args):
    result = fn(*args)
    return run(result) if asyncio.iscoroutine(result) else result


def test_harden_lets_model_retry_propagate_for_pydantic_ais_own_machinery():
    def retry():
        raise ModelRetry("try again")

    with pytest.raises(ModelRetry):
        run(_harden("retry", retry)())


def test_fail_pending_gives_an_in_flight_call_a_terminal_failed_event():
    async def scenario():
        events = []

        async def sink(event):
            events.append(event)

        reporter = _ToolCallReporter(sink)
        await reporter.stream_event(FunctionToolCallEvent(
            part=ToolCallPart(tool_name="search_knowledge", args={}, tool_call_id="c9")))
        await reporter.fail_pending("the model run aborted")
        return events

    events = run(scenario())
    assert [e["status"] for e in events] == ["in_progress", "failed"]
    assert events[-1]["tool_name"] == "search_knowledge"
    assert events[-1]["error"] == "the model run aborted"


def test_fail_pending_does_not_reopen_an_already_terminal_call():
    async def scenario():
        events = []

        async def sink(event):
            events.append(event)

        reporter = _ToolCallReporter(sink)
        await reporter.stream_event(_result({"text": "done"}))  # completes call c1
        await reporter.fail_pending("aborted")
        return events

    events = run(scenario())
    assert [e["status"] for e in events] == ["completed"]
