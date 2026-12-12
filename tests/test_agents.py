import asyncio
from unittest.mock import patch

from pydantic_ai import Tool
from pydantic_ai.messages import (
    ModelResponse, RetryPromptPart, TextPart, ToolCallPart, ToolReturnPart, UserPromptPart,
)
from pydantic_ai.models.function import FunctionModel
from pydantic_ai.models.test import TestModel

from subconscious_engine.agents import AgentManager
from subconscious_engine.configuration.models import ModelConfig
from subconscious_engine.tools.filesystem_tools import filesystem_tool_entries


def run(coro):
    return asyncio.run(coro)


def test_approved_tool_resumes_the_agent_and_produces_a_final_response():
    async def scenario():
        events: list[str] = []

        async def approved_action() -> str:
            events.append("tool")
            return "tool-returned"

        async def approve(call) -> bool:
            assert call.tool_name == "approved_action"
            assert events == []
            events.append("approval")
            return True

        tool = Tool(approved_action, name="approved_action",
                    description="A test tool.", requires_approval=True)
        config = ModelConfig(id="test", provider="openai", model="test")
        with patch.object(AgentManager, "_model", return_value=TestModel(
            call_tools=["approved_action"], custom_output_text="completed"
        )):
            result = await AgentManager().execute(config, "do the action", [], [tool], approve)

        assert result.text == "completed"
        assert events == ["approval", "tool"]
        assert result.tool_records[0] == {
            "toolName": "approved_action", "input": {}, "approval": "approved",
        }
        assert any(record.get("toolName") == "approved_action"
                   and record.get("output") == "tool-returned"
                   for record in result.tool_records)

    run(scenario())


def test_denied_tool_does_not_run_and_the_agent_still_completes_its_turn():
    async def scenario():
        tool_calls = 0

        async def denied_action() -> str:
            nonlocal tool_calls
            tool_calls += 1
            return "should not run"

        async def deny(call) -> bool:
            assert call.tool_name == "denied_action"
            return False

        tool = Tool(denied_action, name="denied_action",
                    description="A test tool.", requires_approval=True)
        config = ModelConfig(id="test", provider="openai", model="test")
        with patch.object(AgentManager, "_model", return_value=TestModel(
            call_tools=["denied_action"], custom_output_text="completed"
        )):
            result = await AgentManager().execute(config, "do the action", [], [tool], deny)

        assert result.text == "completed"
        assert tool_calls == 0
        assert result.tool_records[0] == {
            "toolName": "denied_action", "input": {}, "approval": "denied",
        }
        assert any(record.get("toolName") == "denied_action"
                   and record.get("output") == "The tool call was denied."
                   for record in result.tool_records)

    run(scenario())


def test_binary_file_read_failure_is_returned_to_model_and_turn_continues(tmp_path):
    async def scenario():
        pdf = tmp_path / "document.pdf"
        pdf.write_bytes(b"%PDF-1.7\n\xff\xfe\x00binary\n%%EOF")
        read_factory = next(
            factory for _, name, _, factory in filesystem_tool_entries()
            if name == "read_filesystem_file"
        )
        read_tool = Tool(read_factory(None), name="read_filesystem_file",
                         description="Read a text file.")
        calls = 0

        def model(messages, _info):
            nonlocal calls
            calls += 1
            if calls == 1:
                return ModelResponse(parts=[ToolCallPart(
                    "read_filesystem_file", {"path": str(pdf)}, "read-pdf"
                )])
            returns = [
                part for message in messages for part in message.parts
                if isinstance(part, ToolReturnPart) and part.tool_call_id == "read-pdf"
            ]
            assert len(returns) == 1
            assert returns[0].content["status"] == "error"
            assert "error" in returns[0].content
            return ModelResponse(parts=[TextPart("I could not read the PDF, but can still rename it.")])

        config = ModelConfig(id="test", provider="openai", model="test")
        with patch.object(AgentManager, "_model", return_value=FunctionModel(model)):
            result = await AgentManager().execute(
                config, "Inspect and rename the PDF", [], [read_tool],
                lambda _call: asyncio.sleep(0, result=True),
            )

        assert calls == 2
        assert result.text == "I could not read the PDF, but can still rename it."
        assert any(
            record.get("toolName") == "read_filesystem_file"
            and record.get("output", {}).get("status") == "error"
            for record in result.tool_records
        )

    run(scenario())


def test_streaming_includes_the_first_chunk_of_a_text_part():
    async def scenario():
        async def stream(messages, info):
            yield "Hel"
            yield "lo"

        async def approve(call) -> bool:
            return True

        deltas: list[str] = []

        async def sink(event) -> None:
            if event.get("type") == "model.delta":
                deltas.append(event["delta"])

        config = ModelConfig(id="test", provider="openai", model="test")
        with patch.object(AgentManager, "_model",
                          return_value=FunctionModel(stream_function=stream)):
            result = await AgentManager().execute(config, "hi", [], [], approve, event_sink=sink)

        assert "".join(deltas) == "Hello"
        assert result.text == "Hello"

    run(scenario())


def test_a_tool_that_raises_or_keeps_asking_to_retry_never_ends_the_turn():
    """Every tool failure goes back to the model as a result; the model then decides."""
    from pydantic_ai import ModelRetry

    async def scenario():
        def explode(path: str) -> str:
            raise RuntimeError(f"disk {path} is offline")

        def picky(value: int) -> str:
            raise ModelRetry("value must be even")

        tools = [Tool(explode, name="explode", description="Raises."),
                 Tool(picky, name="picky", description="Always asks to retry.")]
        seen: list[tuple[str, object]] = []
        calls = 0

        def model(messages, _info):
            nonlocal calls
            calls += 1
            for message in messages:
                for part in message.parts:
                    if isinstance(part, ToolReturnPart):
                        seen.append((part.tool_name, part.content))
            if calls == 1:
                return ModelResponse(parts=[ToolCallPart("explode", {"path": "C:"}, "e1")])
            if calls <= 7:  # keep calling the tool that always asks to retry
                return ModelResponse(parts=[ToolCallPart("picky", {"value": calls}, f"p{calls}")])
            return ModelResponse(parts=[TextPart("I tried two ways; here is what failed.")])

        config = ModelConfig(id="test", provider="openai", model="test")
        with patch.object(AgentManager, "_model", return_value=FunctionModel(model)):
            result = await AgentManager().execute(
                config, "Clean up C:", [], tools, lambda _call: asyncio.sleep(0, result=True))

        assert result.text == "I tried two ways; here is what failed."
        explode_result = next(content for name, content in seen if name == "explode")
        assert explode_result["status"] == "error" and "offline" in explode_result["error"]
        # After its retry budget, the retrying tool is answered with an error result too.
        assert any(name == "picky" and isinstance(content, dict) and content.get("status") == "error"
                   for name, content in seen)

    run(scenario())


def test_invalid_arguments_and_unknown_tools_past_the_retry_limit_never_end_the_turn():
    """Running out of retries is a tool failure too: the model is told and keeps control."""
    from subconscious_engine.agents import DEFAULT_TOOL_RETRIES, tool_retry_limit

    async def scenario():
        def needs_int(count: int) -> str:
            return f"ok {count}"

        tools = [Tool(needs_int, name="needs_int", description="Takes an integer.")]
        returns: list[tuple[str, object]] = []
        retry_prompts: list[str] = []
        notes: list[str] = []
        calls = 0

        def model(messages, _info):
            nonlocal calls
            calls += 1
            last = messages[-1]
            for part in last.parts:
                if isinstance(part, ToolReturnPart):
                    returns.append((part.tool_name, part.content))
                elif isinstance(part, RetryPromptPart):
                    retry_prompts.append(part.tool_name)
                elif isinstance(part, UserPromptPart) and "Tool error" in str(part.content):
                    notes.append(str(part.content))
            # Bad arguments until the limit is spent, then a tool that does not exist until
            # that limit is spent too, then an answer.
            if calls <= DEFAULT_TOOL_RETRIES + 1:
                return ModelResponse(parts=[ToolCallPart("needs_int", {"count": "many"}, f"n{calls}")])
            if not notes:
                return ModelResponse(parts=[ToolCallPart("no_such_tool", {}, f"u{calls}")])
            return ModelResponse(parts=[TextPart("Done another way.")])

        config = ModelConfig(id="test", provider="openai", model="test")
        with patch.object(AgentManager, "_model", return_value=FunctionModel(model)):
            result = await AgentManager().execute(
                config, "Count", [], tools, lambda _call: asyncio.sleep(0, result=True))

        assert result.text == "Done another way."
        # Three retries were offered, then the fourth bad call got an error result instead.
        assert retry_prompts.count("needs_int") == DEFAULT_TOOL_RETRIES
        error = next(content for name, content in returns if name == "needs_int")
        assert error["status"] == "error" and "still invalid" in error["error"]
        # The unknown tool ran out of retries inside pydantic-ai; the run continued with a note.
        assert notes and "no_such_tool" in notes[0]

        # The user's setting applies through the turn's context variable.
        calls, retry_prompts[:] = 0, []
        token = tool_retry_limit.set(1)
        try:
            def once(messages, _info):
                nonlocal calls
                calls += 1
                if calls <= 2:
                    return ModelResponse(parts=[ToolCallPart("needs_int", {"count": "x"}, f"m{calls}")])
                return ModelResponse(parts=[TextPart("ok")])
            with patch.object(AgentManager, "_model", return_value=FunctionModel(once)):
                assert (await AgentManager().execute(
                    config, "Count", [], tools, lambda _call: asyncio.sleep(0, result=True))).text == "ok"
        finally:
            tool_retry_limit.reset(token)
        assert calls == 3  # one retry, then the error result, then the answer

    run(scenario())


def test_tool_retry_limit_setting_is_parsed_and_clamped():
    from subconscious_engine.agents import DEFAULT_TOOL_RETRIES, MAX_TOOL_RETRIES, parse_tool_retry_limit

    assert DEFAULT_TOOL_RETRIES == 3
    assert parse_tool_retry_limit("5") == 5
    assert parse_tool_retry_limit(" 0 ") == 0
    assert parse_tool_retry_limit("99") == MAX_TOOL_RETRIES
    assert parse_tool_retry_limit("-2") == 0
    assert parse_tool_retry_limit("lots") == DEFAULT_TOOL_RETRIES
    assert parse_tool_retry_limit(None) == DEFAULT_TOOL_RETRIES
