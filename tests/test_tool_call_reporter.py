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
