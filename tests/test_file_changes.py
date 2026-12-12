"""Text-file changes recorded by the filesystem tools and stored with the tool call."""

import asyncio
import json
from types import SimpleNamespace

from subconscious_engine import file_changes
from subconscious_engine.agents import ResilientToolset, _ToolCallReporter
from subconscious_engine.tool_events import tool_call_event
from subconscious_engine.tools.filesystem_tools import filesystem_tool_entries
from subconscious_engine.turn_log import TurnLog


def run(coro):
    return asyncio.run(coro)


def tools(tmp_path):
    context = SimpleNamespace(scope=None, database=None, workspace_uuid=None)
    return {name: factory(context) for _, name, _, factory in filesystem_tool_entries()}


def test_build_change_makes_a_unified_diff_without_file_header():
    change = file_changes.build_change("/a.txt", "one\ntwo\nthree\n", "one\n2\nthree\nfour\n")
    assert change["op"] == "modified"
    assert change["added"] == 2 and change["removed"] == 1 and change["truncated"] is False
    assert change["diff"].splitlines()[0].startswith("@@")
    assert "-two" in change["diff"] and "+2" in change["diff"] and "+four" in change["diff"]
    assert "---" not in change["diff"].splitlines()[0]


def test_created_deleted_and_identical():
    created = file_changes.build_change("/a", None, "x\ny")
    assert created["op"] == "created" and created["added"] == 2 and created["removed"] == 0
    deleted = file_changes.build_change("/a", "x\ny", None)
    assert deleted["op"] == "deleted" and deleted["removed"] == 2
    same = file_changes.build_change("/a", "x", "x")
    assert same["diff"] == "" and same["added"] == 0
    assert file_changes.build_change("/a", None, None) is None


def test_a_large_diff_is_cut_at_a_line_and_marked_truncated():
    after = "\n".join(f"line {number} " + "x" * 80 for number in range(10000))
    change = file_changes.build_change("/big", "", after)
    assert change["truncated"] is True and change["added"] == 10000
    assert len(change["diff"]) <= file_changes.MAX_DIFF_CHARS
    assert change["diff"].splitlines()[-1].startswith("+line ")


def test_write_create_and_delete_record_their_changes(tmp_path):
    async def scenario():
        entries = tools(tmp_path)
        target = tmp_path / "note.txt"
        with file_changes.capture_changes() as made:
            await entries["create_filesystem_file"](str(target), "a\nb\n")
        assert made[0]["op"] == "created" and made[0]["path"] == str(target)
        with file_changes.capture_changes() as made:
            result = await entries["write_filesystem_file"](str(target), "a\nB\n")
        assert made[0]["op"] == "modified" and "+B" in made[0]["diff"] and "-b" in made[0]["diff"]
        assert "diff" not in json.dumps(result)  # the model's result carries no diff
        with file_changes.capture_changes() as made:
            await entries["delete_filesystem_path"](str(target))
        assert made[0]["op"] == "deleted" and made[0]["removed"] == 2

    run(scenario())


def test_binary_and_non_text_files_record_nothing(tmp_path):
    async def scenario():
        entries = tools(tmp_path)
        binary = tmp_path / "part.dwg"
        binary.write_bytes(b"\x00\x01\xff\xfe binary")
        with file_changes.capture_changes() as made:
            await entries["write_filesystem_file"](str(binary), "now text")
        assert made == []  # the old content was binary: no diff to show
        binary.write_bytes(b"\x00\x01 binary again")
        with file_changes.capture_changes() as made:
            await entries["delete_filesystem_path"](str(binary))
        assert made == []

    run(scenario())


def test_recording_outside_a_tool_call_is_a_no_op(tmp_path):
    file_changes.record_change(tmp_path / "x.txt", "a", "b")  # no collector open: nothing raised


def test_the_toolset_hands_the_change_to_the_reporter_and_the_turn_log_stores_it(tmp_path):
    async def scenario():
        entries = tools(tmp_path)
        target = tmp_path / "doc.md"
        target.write_text("old\n")
        changes = {}

        class Wrapped:
            async def call_tool(self, name, args, ctx, tool):
                return await entries["write_filesystem_file"](**args)

        toolset = ResilientToolset(Wrapped(), changes=changes)
        ctx = SimpleNamespace(tool_call_id="c1", retry=0, max_retries=1)
        await toolset.call_tool("write_filesystem_file", {"path": str(target), "content": "new\n"}, ctx, None)
        assert changes["c1"]["op"] == "modified"

        events = []

        async def sink(event):
            events.append(event)

        reporter = _ToolCallReporter(sink, (), changes)
        from pydantic_ai import FunctionToolResultEvent
        from pydantic_ai.messages import ToolReturnPart
        part = ToolReturnPart(tool_name="write_filesystem_file", content={"status": "written"}, tool_call_id="c1")
        await reporter.stream_event(FunctionToolResultEvent(part))
        done = [event for event in events if event["status"] == "completed"][0]
        assert done["changes"]["op"] == "modified" and "changes" not in done.get("output", {})
        assert changes == {}  # handed over once

        stored = []

        async def persist(role, content, telemetry=None):
            stored.append((role, json.loads(content) if role == "tool" else content))

        log = TurnLog(persist)
        await log.record(tool_call_event(tool_call_id="c1", tool_name="write_filesystem_file",
                                         status="in_progress", arguments={"path": str(target)}))
        await log.record(done)
        await log.finish("done")
        record = [content for role, content in stored if role == "tool"][0]
        assert record["changes"]["added"] == 1 and record["changes"]["path"] == str(target)

    run(scenario())
