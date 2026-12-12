""" Pydantic AI model construction, history conversion, and approval resumption """

import logging
import os
from contextvars import ContextVar
from typing import Any
from dataclasses import dataclass, replace
from collections.abc import Awaitable, Callable, Collection, Sequence

from pydantic_ai.models import Model
from pydantic_ai.providers.bedrock import BedrockProvider
from pydantic_ai.models.bedrock import BedrockConverseModel
from pydantic_ai import (
    Agent, AgentRunResultEvent, DeferredToolRequests, DeferredToolResults,
    Tool, UsageLimits,
)
from pydantic_ai.exceptions import (
    ApprovalRequired, CallDeferred, IncompleteToolCall, ModelRetry, UnexpectedModelBehavior,
)
from pydantic_core import ValidationError
from pydantic_ai.toolsets import FunctionToolset, WrapperToolset
from pydantic_ai.messages import (
    FunctionToolCallEvent,
    FunctionToolResultEvent,
    PartDeltaEvent,
    PartStartEvent,
    TextPart,
    TextPartDelta,
    ModelMessage,
    ModelRequest,
    ModelResponse,
    RetryPromptPart,
    ToolReturnPart,
    UserPromptPart,
    SystemPromptPart
)

from subconscious_engine.configuration.models import ModelConfig
from subconscious_engine.media.tool_media import prune_stale_media
from subconscious_engine.file_changes import capture_changes, merge_changes
from subconscious_engine.model_text import ModelTextFilter, clean_model_text
from subconscious_engine.model_providers import (
    BEDROCK, build_model, configured_api_type, provider_spec,
)
from subconscious_engine.tool_events import (
    COMPLETED, FAILED, IN_PROGRESS, PENDING, TERMINAL_STATUSES, tool_call_event,
)


_LOG = logging.getLogger(__name__)


# Variable setup
ApprovalCallback = Callable[[Any], Awaitable[bool]]
AgentEventCallback = Callable[[dict[str, Any]], Awaitable[None]]
SteeringSource = Callable[[], Awaitable[list[str]]]

# Set by the transport for the running turn. Returns user messages that arrived while
# the agent was working; they are injected before the next model request.
steering_source: ContextVar[SteeringSource | None] = ContextVar("steering_source", default=None)

# Set by the transport for the running turn: the user's tool retry limit (Settings > General).
# Read by every model call of the turn, graph nodes included; None means DEFAULT_TOOL_RETRIES.
tool_retry_limit: ContextVar[int | None] = ContextVar("tool_retry_limit", default=None)


# =================================================================================================
# DESIGN RULE: A TOOL CAN NEVER STOP EXECUTION. Do not change this.
#
# This is an agentic framework. Tool errors are expected: a page changed, a file is missing, the
# model passed bad arguments, a client did not answer, a tool raised, a tool kept asking for a
# retry. None of that may end the turn or interrupt the graph. Every tool failure is returned to
# the model (or to the next graph node) as the tool's result, and the model decides what to do
# next: try again, try another tool, or tell the user. That includes running out of retries.
#
# Only two things stop a run: the user pressing Stop (cancellation), and the model/graph finishing
# (a final answer, an end node). Model/provider failures (the model API is down) are not tool
# failures and still end the turn.
#
# pydantic-ai does the opposite by default: an exception a tool raises aborts the run, and a tool
# whose arguments fail validation (or that raises ModelRetry) more often than its retry budget
# raises UnexpectedModelBehavior. ResilientToolset and the recovery in AgentManager.execute undo
# both. If you add a new tool path, keep it behind them; never let a tool exception escape.
# =================================================================================================

# The tool retry limit: how many times in a row the model may get one tool's arguments wrong (or
# the tool may ask for a retry) before that call is answered with an error result instead of
# another retry. Reaching it does not stop anything. The user sets it in Settings > General
# (stored as the engine-wide ``tool_retry_limit`` setting).
DEFAULT_TOOL_RETRIES = 3
MAX_TOOL_RETRIES = 10
TOOL_RETRY_SETTING = "tool_retry_limit"

# Marks arguments that still failed validation once the retry budget was spent.
_INVALID_ARGUMENTS = "__subconscious_invalid_arguments__"


def parse_tool_retry_limit(value: Any) -> int:
    """The stored setting as a limit in 0..MAX_TOOL_RETRIES; junk gives the default."""
    try:
        number = int(str(value).strip())
    except (TypeError, ValueError):
        return DEFAULT_TOOL_RETRIES
    return max(0, min(MAX_TOOL_RETRIES, number))


def tool_error_result(tool_name: str, message: str) -> dict[str, Any]:
    """What the model reads when a tool failed: it can try something else."""
    return {"status": "error", "tool": tool_name, "error": message or "The tool failed."}


class _LastChanceValidator:
    """Arguments validator for a tool whose retry budget is spent.

    pydantic-ai validates arguments before the toolset sees the call, and a validation error past
    the budget would end the run. This one hands the errors on as a marked argument instead, so
    ``ResilientToolset.call_tool`` can answer the call with an error result.
    """

    def __init__(self, inner: Any) -> None:
        self._inner = inner

    @staticmethod
    def _invalid(error: ValidationError) -> dict[str, Any]:
        problems = "; ".join(
            f"{'.'.join(str(part) for part in item.get('loc', ())) or 'arguments'}: {item.get('msg')}"
            for item in error.errors(include_url=False))
        return {_INVALID_ARGUMENTS: problems or str(error)}

    def validate_json(self, data: Any, *args: Any, **kwargs: Any) -> Any:
        try:
            return self._inner.validate_json(data, *args, **kwargs)
        except ValidationError as error:
            return self._invalid(error)

    def validate_python(self, data: Any, *args: Any, **kwargs: Any) -> Any:
        try:
            return self._inner.validate_python(data, *args, **kwargs)
        except ValidationError as error:
            return self._invalid(error)


@dataclass
class ResilientToolset(WrapperToolset[Any]):
    """No tool failure ends a turn: the failure goes back to the model as the tool's result.

    See the DESIGN RULE above. An exception a tool raises becomes an ``{"status": "error", ...}``
    result (the tool card shows it as failed). A retry (bad arguments or ``ModelRetry``) is
    offered while the budget lasts; past it, the call is answered with an error result too.
    Approval and deferral signals are control flow and pass through.

    ``changes``, when given, collects the text-file changes each call made, by tool call id
    (see ``file_changes``); the turn's ``_ToolCallReporter`` attaches them to the call's event.
    """

    changes: dict[str, dict[str, Any]] | None = None

    async def get_tools(self, ctx: Any) -> dict[str, Any]:
        tools = await self.wrapped.get_tools(ctx)
        retries = getattr(ctx, "retries", None) or {}
        return {
            name: replace(tool, args_validator=_LastChanceValidator(tool.args_validator))
            if retries.get(name, 0) >= tool.max_retries else tool
            for name, tool in tools.items()
        }

    async def call_tool(self, name: str, tool_args: dict[str, Any], ctx: Any, tool: Any) -> Any:
        if isinstance(tool_args, dict) and _INVALID_ARGUMENTS in tool_args:
            return tool_error_result(
                name, f"The arguments were still invalid after {ctx.max_retries} retries: "
                      f"{tool_args[_INVALID_ARGUMENTS]}. Check the tool's parameters or use another tool.")
        try:
            with capture_changes() as made:
                try:
                    return await self.wrapped.call_tool(name, tool_args, ctx, tool)
                finally:
                    change = merge_changes(made)
                    call_id = getattr(ctx, "tool_call_id", None)
                    if change is not None and self.changes is not None and isinstance(call_id, str):
                        self.changes[call_id] = change
        except (ApprovalRequired, CallDeferred):
            raise
        except ModelRetry as error:
            if ctx.retry < ctx.max_retries:
                raise
            return tool_error_result(name, error.message)
        except Exception as error:
            _LOG.warning("agents.ResilientToolset.call_tool: tool %r failed; returning the error "
                         "to the model", name, exc_info=True)
            return tool_error_result(name, str(error) or error.__class__.__name__)


def _is_retry_exhaustion(error: BaseException) -> bool:
    """pydantic-ai ran out of retries for a tool call.

    "Tool 'x' exceeded max retries" is a tool's own budget; "Exceeded maximum retries (n) for
    output validation" is the run's budget, which pydantic-ai also spends on calls to a tool name
    that does not exist. ``IncompleteToolCall`` (the model hit its token limit mid-call) is a
    model problem, not a tool failure, and is not recovered.
    """
    if not isinstance(error, UnexpectedModelBehavior) or isinstance(error, IncompleteToolCall):
        return False
    message = str(error).casefold()
    return "exceeded max retries" in message or "exceeded maximum retries" in message


def _recovery_note(messages: list[ModelMessage], available: Sequence[str]) -> str:
    """Tell the model which tool call kept failing and why, and what it can use instead."""
    failures: list[str] = []
    if messages and isinstance(messages[-1], ModelRequest):
        for part in messages[-1].parts:
            if isinstance(part, RetryPromptPart) and part.tool_name:
                reason = part.content if isinstance(part.content, str) else "invalid arguments"
                failures.append(f"'{part.tool_name}' ({str(reason)[:300]})")
    what = ("Your calls to " + ", ".join(failures)) if failures else "Your last tool call"
    tools = ", ".join(available) if available else "none"
    return (f"Tool error: {what} kept failing, so they were not run. Do not repeat them. "
            f"Use one of the available tools with valid arguments, or continue without them. "
            f"Available tools: {tools}.")


def _with_recovery_note(messages: list[ModelMessage], note: str) -> list[ModelMessage]:
    """``messages`` with ``note`` added to the request about to be sent to the model."""
    part = UserPromptPart(content=note)
    out = list(messages)
    if out and isinstance(out[-1], ModelRequest):
        out[-1] = replace(out[-1], parts=[*out[-1].parts, part])
    else:
        out.append(ModelRequest(parts=[part]))
    return out


def _steering_processor(source: SteeringSource):
    async def inject(messages: list[ModelMessage]) -> list[ModelMessage]:
        texts = await source()
        if not texts:
            return messages
        part = UserPromptPart(content=(
            "The user sent additional input while you were working. "
            "Take it into account and continue the task:\n\n" + "\n\n".join(texts)))
        out = list(messages)
        if out and isinstance(out[-1], ModelRequest):
            out[-1] = replace(out[-1], parts=[*out[-1].parts, part])
        else:
            out.append(ModelRequest(parts=[part]))
        return out
    return inject


@dataclass(frozen=True, slots=True)
class AgentExecutionResult:
    text: str
    tool_records: list[dict[str, Any]]
    prompt_tokens: int = 0
    completion_tokens: int = 0


class _ToolCallReporter:
    """Turns the model stream's tool activity into ``tool.call`` events.

    One reporter lives for a whole ``execute`` call because an approved tool is reported
    across two model runs: ``pending`` before the question, then ``in_progress`` and a
    terminal status after the agent resumes. A call reports each status at most once, and
    nothing after a terminal one.
    """

    def __init__(self, sink: AgentEventCallback | None, gated: Collection[str] = (),
                 changes: dict[str, dict[str, Any]] | None = None) -> None:
        self._sink = sink
        self._changes = changes if changes is not None else {}
        # Tools that need approval: the model stream announces their call before it is
        # deferred, which must not read as "running".
        self._gated = frozenset(gated)
        self._approved: set[str] = set()
        self._last: dict[str, str] = {}
        self._titles: dict[str, str] = {}
        self._names: dict[str, str] = {}

    async def _emit(self, call_id: str, name: str, status: str, **fields: Any) -> None:
        if self._sink is None or self._last.get(call_id) == status \
                or self._last.get(call_id) in TERMINAL_STATUSES:
            return
        self._last[call_id] = status
        self._names[call_id] = name
        event = tool_call_event(tool_call_id=call_id, tool_name=name, status=status,
                                title=self._titles.get(call_id), **fields)
        self._titles.setdefault(call_id, event["title"])
        await self._sink(event)

    async def awaiting_approval(self, call: Any) -> None:
        await self._emit(call.tool_call_id, call.tool_name, PENDING, arguments=call.args_as_dict())

    def approve(self, call: Any) -> None:
        self._approved.add(call.tool_call_id)

    async def denied(self, call: Any) -> None:
        await self._emit(call.tool_call_id, call.tool_name, FAILED, error="The tool call was denied.")

    async def fail_pending(self, error: str) -> None:
        """Give every call still mid-flight a terminal ``failed`` event.

        Called when the model run aborts before a tool produced its result, so the UI never
        leaves a call stuck on ``pending``/``in_progress`` and every started call is closed.
        """
        for call_id, status in list(self._last.items()):
            if status not in TERMINAL_STATUSES:
                await self._emit(call_id, self._names.get(call_id, "tool"), FAILED, error=error)

    async def stream_event(self, event: Any) -> None:
        if isinstance(event, FunctionToolCallEvent):
            part = event.part
            if part.tool_name in self._gated and part.tool_call_id not in self._approved:
                return
            await self._emit(part.tool_call_id, part.tool_name, IN_PROGRESS,
                             arguments=part.args_as_dict())
        elif isinstance(event, FunctionToolResultEvent):
            result = event.result
            call_id, name = result.tool_call_id, result.tool_name or "tool"
            if isinstance(result, RetryPromptPart):
                await self._emit(call_id, name, FAILED, error=str(result.content))
            elif getattr(result, "outcome", "success") == "success":
                content = result.content
                if isinstance(content, dict) and content.get("status") == "error":
                    # The tool handled its own failure and reported it as a result: show the
                    # call as failed (with the reason), not as completed.
                    reason = content.get("error") or content.get("message")
                    await self._emit(call_id, name, FAILED, output=content,
                                     error=str(reason) if reason else "The tool call failed.")
                else:
                    await self._emit(call_id, name, COMPLETED, output=content,
                                     changes=self._changes.pop(call_id, None))
            else:
                await self._emit(call_id, name, FAILED, output=result.content,
                                 error=f"The tool call {getattr(result, 'outcome', 'failed')}.")


class AgentManager:
    async def execute(self, config: ModelConfig, prompt: str | Sequence[Any],
                      history: Sequence[tuple[str, str]], tools: Sequence[Tool[Any]],
                      approve: ApprovalCallback,
                      system_prompt: str | Sequence[str] | None = None,
                      event_sink: AgentEventCallback | None = None,
                      tool_retries: int | None = None) -> AgentExecutionResult:
        """Execute one LLM node; a node prompt overrides the legacy model prompt.

        ``tool_retries`` overrides the user's tool retry limit (Settings > General), which the
        transport sets per turn in ``tool_retry_limit``; neither set uses ``DEFAULT_TOOL_RETRIES``. No tool failure ends this run (see the DESIGN RULE above).
        """
        if config.id.casefold() == "echo" or config.provider.casefold() == "subconscious":
            text = prompt if isinstance(prompt, str) else "\n".join(
                item for item in prompt if isinstance(item, str)
            )
            if event_sink is not None and text:
                await event_sink({"type": "model.delta", "delta": text})
            return AgentExecutionResult(text, [])
        model = self._model(config)
        resolved_prompt = system_prompt if system_prompt is not None else config.system_prompt
        source = steering_source.get()
        # Tool images (screens) go stale after the next action: keep only the newest in context.
        processors: list[Any] = [prune_stale_media()]
        if source:
            processors.append(_steering_processor(source))
        # The conversation as last sent to the model, so a run pydantic-ai ends on its own
        # (retries exhausted on a call ResilientToolset cannot see) resumes from there.
        sent: list[list[ModelMessage]] = [[]]

        def remember(history_messages: list[ModelMessage]) -> list[ModelMessage]:
            sent[0] = list(history_messages)
            return history_messages

        processors.append(remember)
        if tool_retries is None:
            tool_retries = tool_retry_limit.get()
        retries = parse_tool_retry_limit(
            DEFAULT_TOOL_RETRIES if tool_retries is None else tool_retries)
        for tool in tools:
            # Every tool gets the user's limit (a tool built elsewhere may carry pydantic-ai's
            # budget of 1, which an earlier Agent sets on tools without one).
            tool.max_retries = retries
        # Text-file changes the tools made, by tool call id; handed to the reporter below.
        changes: dict[str, dict[str, Any]] = {}
        agent = Agent(model, output_type=[str, DeferredToolRequests],
                      system_prompt=resolved_prompt or (),
                      # ``retries`` also covers calls to a tool name that does not exist.
                      retries=retries,
                      toolsets=[ResilientToolset(FunctionToolset(list(tools), max_retries=retries),
                                                 changes=changes)],
                      history_processors=processors)
        messages = self._history(history)
        deferred: DeferredToolResults | None = None
        user_prompt: str | Sequence[Any] | None = prompt
        records: list[dict[str, Any]] = []
        seen_returns: set[str] = set()
        prompt_tokens = 0
        completion_tokens = 0
        usage_limits = UsageLimits(request_limit=None, tool_calls_limit=None)
        reporter = _ToolCallReporter(
            event_sink, [tool.name for tool in tools if getattr(tool, "requires_approval", False)],
            changes)
        while True:
            run_arguments = {
                "message_history": messages,
                "deferred_tool_results": deferred,
                "usage_limits": usage_limits,
            }
            try:
                result = await self._run_once(agent, user_prompt, run_arguments, event_sink, reporter)
            except UnexpectedModelBehavior as error:
                # A tool call ran out of retries where no toolset can catch it (pydantic-ai
                # checks unknown tool names itself). That is a tool failure, and a tool failure
                # never ends the run: hand it to the model and continue from where it was.
                if not _is_retry_exhaustion(error) or not sent[0]:
                    raise
                _LOG.warning("agents.AgentManager.execute: %s; continuing the run with the error "
                             "reported to the model", error)
                messages = _with_recovery_note(
                    sent[0], _recovery_note(sent[0], [tool.name for tool in tools]))
                user_prompt, deferred = None, None
                continue
            usage = result.usage()
            prompt_tokens += usage.input_tokens
            completion_tokens += usage.output_tokens
            self._collect_returns(result.new_messages(), records, seen_returns)
            if isinstance(result.output, str):
                text = clean_model_text(result.output)
                if not text.strip():
                    text = clean_model_text(self._latest_response_text(result.new_messages()))
                if not text.strip():
                    raise RuntimeError("The model completed without an assistant response.")
                return AgentExecutionResult(text, records, prompt_tokens, completion_tokens)
            requests = result.output
            deferred = DeferredToolResults()
            for call in requests.approvals:
                await reporter.awaiting_approval(call)
                approved = await approve(call)
                if approved:
                    reporter.approve(call)
                else:
                    await reporter.denied(call)
                deferred.approvals[call.tool_call_id] = approved
                records.append({"toolName": call.tool_name, "input": call.args_as_dict(),
                                "approval": "approved" if approved else "denied"})
            for call in requests.calls:
                deferred.calls[call.tool_call_id] = "External tool execution is unavailable."
            messages = result.all_messages()
            user_prompt = None

    @staticmethod
    async def _run_once(agent: Agent[Any, Any], user_prompt: Any, run_arguments: dict[str, Any],
                        event_sink: AgentEventCallback | None, reporter: "_ToolCallReporter") -> Any:
        """One pydantic-ai run, streamed to ``event_sink`` when there is one."""
        if event_sink is None:
            return await agent.run(user_prompt, **run_arguments)
        result = None
        # Some models leak their tool-call markup (DeepSeek's DSML function_calls
        # marker) into the text; it is filtered out of the stream before anyone sees it.
        text_filter = ModelTextFilter()
        sink = event_sink

        async def emit_text(delta: str) -> None:
            visible = text_filter.feed(delta)
            if visible:
                await sink({"type": "model.delta", "delta": visible})

        async def flush_text() -> None:
            tail = text_filter.flush()
            if tail:
                await sink({"type": "model.delta", "delta": tail})

        try:
            async for event in agent.run_stream_events(user_prompt, **run_arguments):
                if isinstance(event, PartStartEvent) and isinstance(event.part, TextPart):
                    # The first chunk of a text part arrives with its start event,
                    # not as a delta; without this it was never streamed.
                    if event.part.content:
                        await emit_text(event.part.content)
                elif isinstance(event, PartDeltaEvent) and isinstance(event.delta, TextPartDelta):
                    await emit_text(event.delta.content_delta)
                elif isinstance(event, AgentRunResultEvent):
                    await flush_text()
                    result = event.result
                else:
                    # Text said before a tool call ends there: release the held tail.
                    await flush_text()
                    await reporter.stream_event(event)
            await flush_text()
        except Exception as error:
            # The run aborted: a model/provider error (ends the turn), or a tool call that
            # ran out of retries (execute() reports it to the model and continues). Close any
            # call still mid-flight so the UI never hangs on a pending card.
            _LOG.warning("agents.AgentManager.execute: model run aborted; marking "
                         "pending tool calls failed", exc_info=True)
            await reporter.fail_pending(str(error) or error.__class__.__name__)
            raise
        if result is None:
            raise RuntimeError("The model stream ended without a final result.")
        return result

    @staticmethod
    def _model(config: ModelConfig) -> Model:
        spec = provider_spec(config.provider, configured_api_type(config.extra))
        if spec is not None and spec.api_type == BEDROCK:
            return AgentManager._bedrock_model(config)
        return build_model(config)

    @staticmethod
    def _bedrock_model(config: ModelConfig) -> BedrockConverseModel:
        """Build a Bedrock model using credentials stored with the model configuration."""
        provider_kwargs = {
            key: value
            for key, value in {
                "api_key": (config.api_key or "").strip(),
                "aws_access_key_id": (config.aws_access_key_id or "").strip(),
                "aws_secret_access_key": (config.aws_secret_access_key or "").strip(),
                "aws_session_token": (config.aws_session_token or "").strip(),
                "region_name": AgentManager._bedrock_region(config),
            }.items()
            if value
        }
        provider = BedrockProvider(**provider_kwargs)
        return BedrockConverseModel(config.model, provider=provider)

    @staticmethod
    def _bedrock_region(config: ModelConfig) -> str | None:
        """Resolve a Bedrock region from configuration, ARN, then AWS environment variables."""
        region = (config.region or config.base_url or "").strip()
        if not region and config.model.startswith("arn:aws:bedrock:"):
            parts = config.model.split(":")
            if len(parts) > 3:
                region = parts[3]
        if not region:
            region = (os.environ.get("AWS_REGION") or os.environ.get("AWS_DEFAULT_REGION") or "").strip()
        return region or None

    @staticmethod
    def _history(history: Sequence[tuple[str, str]]) -> list[ModelMessage]:
        messages: list[ModelMessage] = []
        for role, content in history:
            if role == "system":
                messages.append(ModelRequest(parts=[SystemPromptPart(content)]))
            elif role == "user":
                messages.append(ModelRequest(parts=[UserPromptPart(content)]))
            elif role == "assistant":
                messages.append(ModelResponse(parts=[TextPart(content)]))
        return messages

    @staticmethod
    def _latest_response_text(messages: Sequence[ModelMessage]) -> str:
        for message in reversed(messages):
            if not isinstance(message, ModelResponse):
                continue
            text = "".join(
                part.content for part in message.parts if isinstance(part, TextPart)
            )
            if text.strip():
                return text
        return ""

    @staticmethod
    def _collect_returns(messages: Sequence[ModelMessage], records: list[dict[str, Any]],
                         seen: set[str]) -> None:
        for message in messages:
            for part in message.parts:
                if isinstance(part, RetryPromptPart):
                    key = f"retry:{part.tool_call_id}:{part.timestamp.isoformat()}"
                    if key in seen:
                        continue
                    seen.add(key)
                    previous = [
                        int(item.get("retryCount", 0)) for item in records
                        if item.get("toolName") == (part.tool_name or "model")
                    ]
                    records.append({
                        "toolName": part.tool_name or "model",
                        "outcome": "retry",
                        "error": str(part.content),
                        "retryCount": max(previous, default=0) + 1,
                    })
                elif isinstance(part, ToolReturnPart) and part.tool_call_id not in seen:
                    seen.add(part.tool_call_id)
                    records.append({"toolName": part.tool_name, "output": part.content,
                                    "outcome": getattr(part, "outcome", "success")})
