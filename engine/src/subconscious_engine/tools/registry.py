"""Cross-platform time, calculator, and workspace-knowledge tools."""

import ast
from dataclasses import dataclass
from datetime import datetime
import json
import math
import functools
import inspect
import operator
from typing import Any, Callable
from zoneinfo import ZoneInfo, available_timezones

import httpx
from pydantic_ai import ModelRetry, Tool, UnexpectedModelBehavior
from urllib.parse import quote

from subconscious_engine.approval import ApprovalConfig, classify_operation
from subconscious_engine.desktop.service import DesktopService
from subconscious_engine.desktop.tools import (
    FORCED_APPROVAL, SESSION_GATED, SLUG as DESKTOP_SLUG, desktop_tool_entries,
)
from subconscious_engine.media.tool_media import MediaPolicy, shape_tool_result
from subconscious_engine.rag.scope import WorkspaceAccessScope
from subconscious_engine.services.rag_service import RagServiceError, WorkspaceRagService
from subconscious_engine.services.workspace_files import WorkspaceFileService
from subconscious_engine.tools.database_tools import database_tool_entries
from subconscious_engine.tools.filesystem_tools import filesystem_tool_entries
from subconscious_engine.tools.web_tools import web_tool_entries
import logging
_LOG = logging.getLogger(__name__)

ToolFunction = Callable[..., Any]


@dataclass(frozen=True, slots=True)
class ContextFile:
    id: str
    label: str
    root_index: int
    path: str


@dataclass(frozen=True, slots=True)
class ContextAttachment:
    id: str
    name: str
    media_type: str
    content: bytes


@dataclass(frozen=True, slots=True)
class ToolContext:
    rag: WorkspaceRagService
    database: Any
    workspace_uuid: str
    thread_id: int | None = None
    context_files: tuple[ContextFile, ...] = ()
    active_file: ContextFile | None = None
    attachments: tuple[ContextAttachment, ...] = ()
    # Who is calling (a conversation here, or a hive peer) and what the model can take in. A
    # desktop control session is bound to the principal; media decides if images are attached.
    principal: str = ""
    principal_label: str = ""
    media: MediaPolicy = MediaPolicy()
    # No human is present (a trigger run): tools that need one are not offered.
    unattended: bool = False
    # Directory allowlist resolved from workspace -> agent -> thread policy. Authorization,
    # not a hint: RAG, graph and file-context tools must honour it, whatever the model asks.
    scope: WorkspaceAccessScope = WorkspaceAccessScope()
    # Linked accounts: the service that injects credentials, the running agent (None in a plain
    # chat) and whether that agent may only use the connections it was granted.
    connections: Any = None
    agent_uuid: str | None = None
    restrict_connections: bool = False


@dataclass(frozen=True, slots=True)
class ToolSpec:
    slug: str
    name: str
    description: str
    factory: Callable[[ToolContext], ToolFunction]


def _file_summary(file: ContextFile | None) -> dict[str, Any] | None:
    if file is None:
        return None
    return {
        "id": file.id,
        "label": file.label,
        "rootIndex": file.root_index,
        "path": file.path,
    }


def _deep_merge(baseline: dict[str, Any], override: dict[str, Any]) -> dict[str, Any]:
    result = dict(baseline)
    for key, value in override.items():
        if isinstance(value, dict) and isinstance(result.get(key), dict):
            result[key] = _deep_merge(result[key], value)
        else:
            result[key] = value
    return result


def merge_tool_config(workspace_raw: str | None, thread_raw: str | None) -> str | None:
    def parse(raw: str | None) -> dict[str, Any]:
        if not raw:
            return {}
        value = json.loads(raw)
        if not isinstance(value, dict):
            raise ValueError("Stored tool configuration must be a JSON object.")
        return value
    baseline = parse(workspace_raw)
    return json.dumps(_deep_merge(baseline, parse(thread_raw))) if thread_raw else workspace_raw


def _harden(name: str, function: ToolFunction) -> ToolFunction:
    """Wrap a tool callable so an unexpected failure becomes a result, not a dead turn.

    A tool that raises an ordinary exception would otherwise abort the whole model run
    (and the graph that drives it), leaving the call stuck with no terminal event. Instead
    we catch it and return ``{"status": "error", ...}``: pydantic-ai treats that as a normal
    tool return, so the model always gets the failure and can continue the turn, and the UI
    always receives a terminal ``failed`` event (``_ToolCallReporter`` renders this shape).

    Control-flow exceptions are deliberately left to propagate:
    ``asyncio.CancelledError`` (turn interruption/cancellation) and pydantic-ai's own
    ``ModelRetry`` / ``UnexpectedModelBehavior`` (its retry machinery and limits).
    """

    message = ("tools.registry: tool %r failed; returning an error result so the "
               "turn can continue")

    def _error(problem: Exception) -> dict[str, Any]:
        return {"status": "error", "error": str(problem) or problem.__class__.__name__}

    if inspect.iscoroutinefunction(function):
        @functools.wraps(function)
        async def hardened_async(*args: Any, **kwargs: Any) -> Any:
            try:
                return await function(*args, **kwargs)
            except (ModelRetry, UnexpectedModelBehavior):
                raise
            except Exception as problem:
                _LOG.warning(message, name, exc_info=True)
                return _error(problem)
        return hardened_async

    @functools.wraps(function)
    def hardened(*args: Any, **kwargs: Any) -> Any:
        try:
            result = function(*args, **kwargs)
        except (ModelRetry, UnexpectedModelBehavior):
            raise
        except Exception as problem:
            _LOG.warning(message, name, exc_info=True)
            return _error(problem)
        if inspect.isawaitable(result):
            async def settle() -> Any:
                try:
                    return await result
                except (ModelRetry, UnexpectedModelBehavior):
                    raise
                except Exception as problem:
                    _LOG.warning(message, name, exc_info=True)
                    return _error(problem)
            return settle()
        return result

    return hardened


def _with_media(function: ToolFunction, policy: MediaPolicy) -> ToolFunction:
    """Wrap a tool so a ``media`` list in its result becomes images the model can see.

    Nothing changes for results without media, and a model that cannot see gets the text.
    """
    if inspect.iscoroutinefunction(function):
        @functools.wraps(function)
        async def shaped_async(*args: Any, **kwargs: Any) -> Any:
            return shape_tool_result(await function(*args, **kwargs), policy)
        return shaped_async

    @functools.wraps(function)
    def shaped(*args: Any, **kwargs: Any) -> Any:
        result = function(*args, **kwargs)
        if inspect.isawaitable(result):
            async def settle() -> Any:
                return shape_tool_result(await result, policy)
            return settle()
        return shape_tool_result(result, policy)
    return shaped


class ToolRegistry:
    def __init__(self, desktop: DesktopService | None = None) -> None:
        self.desktop = desktop
        self._specs = self._build_specs(desktop)

    @property
    def specs(self) -> tuple[ToolSpec, ...]:
        return tuple(self._specs)

    def catalog(self) -> dict[str, list[dict[str, str]]]:
        result: dict[str, list[dict[str, str]]] = {}
        for spec in self._specs:
            result.setdefault(spec.slug, []).append({"name": spec.name, "doc": spec.description,
                                                     "operation": classify_operation(spec.name)})
        return result

    def tools_for_config(self, raw: str | None, context: ToolContext,
                         approval: ApprovalConfig) -> list[Tool[Any]]:
        config: dict[str, Any] = {}
        if raw:
            parsed = json.loads(raw)
            if not isinstance(parsed, dict):
                raise ValueError("Stored tool configuration must be a JSON object.")
            config = parsed
        if config.get("builtin_enabled", True) is False:
            return []
        builtin_value = config.get("builtin")
        builtin: dict[str, Any] = builtin_value if isinstance(builtin_value, dict) else {}
        tools: list[Tool[Any]] = []
        for spec in self._specs:
            slug_value = builtin.get(spec.slug)
            slug_config: dict[str, Any] = slug_value if isinstance(slug_value, dict) else {}
            if slug_config.get("enabled", True) is False:
                continue
            overrides_value = slug_config.get("tools")
            overrides: dict[str, Any] = overrides_value if isinstance(overrides_value, dict) else {}
            if overrides.get(spec.name, True) is False:
                continue
            if spec.slug == DESKTOP_SLUG and context.unattended:
                continue  # controlling a screen needs a person to consent and to be able to stop it
            function = _harden(spec.name, spec.factory(context))
            if spec.slug == DESKTOP_SLUG:
                function = _with_media(function, context.media)
            if spec.name in FORCED_APPROVAL:
                requires = True
            elif spec.name in SESSION_GATED:
                requires = False  # the user's approval of desktop_request_control covers these
            else:
                requires = approval.requires(spec.name)
            tools.append(Tool(function, name=spec.name, description=spec.description,
                              requires_approval=requires))
        return tools

    @staticmethod
    def _build_specs(desktop: DesktopService | None = None) -> list[ToolSpec]:
        def plain(function: ToolFunction) -> Callable[[ToolContext], ToolFunction]:
            return lambda _: function

        def search_knowledge_tool(context: ToolContext) -> ToolFunction:
            async def search_knowledge(query: str, limit: int = 8, directory: str | None = None,
                                       extensions: list[str] | None = None,
                                       mode: str = "bm25") -> Any:
                try:
                    async with context.database.session() as session:
                        return await context.rag.search(
                            session, context.workspace_uuid, query, mode, limit,
                            scope=context.scope, directory=directory, extensions=extensions)
                except RagServiceError as error:
                    # Report the failure as a tool result so the model can recover and
                    # finish the turn, instead of raising and killing it.
                    _LOG.warning(
                        "tools.registry.search_knowledge: RAG search unavailable; "
                        "returning an error result so the turn can continue", exc_info=True)
                    return {"status": "error", "error": str(error)}
            return search_knowledge

        def search_knowledge_graph_tool(context: ToolContext) -> ToolFunction:
            async def search_knowledge_graph(query: str, limit: int = 10, depth: int = 2,
                                             directory: str | None = None) -> Any:
                try:
                    async with context.database.session() as session:
                        return await context.rag.graph(
                            session, context.workspace_uuid, query, scope=context.scope,
                            directory=directory, depth=depth, limit=limit)
                except RagServiceError as error:
                    _LOG.warning("tools.registry.search_knowledge_graph: unavailable; "
                                 "returning an error result so the turn can continue",
                                 exc_info=True)
                    return {"status": "error", "error": str(error)}
            return search_knowledge_graph

        def inspect_workspace_file_tool(context: ToolContext) -> ToolFunction:
            async def inspect_workspace_file(path: str, root_index: int = 0, offset: int = 0,
                                             max_chars: int = 40_000) -> Any:
                try:
                    async with context.database.session() as session:
                        return await context.rag.inspect_file(
                            session, context.workspace_uuid, root_index, path,
                            scope=context.scope, offset=offset, max_chars=max_chars)
                except RagServiceError as error:
                    _LOG.warning("tools.registry.inspect_workspace_file: refused; "
                                 "returning an error result so the turn can continue",
                                 exc_info=True)
                    return {"status": "error", "error": str(error)}
            return inspect_workspace_file

        def list_context_files_tool(context: ToolContext) -> ToolFunction:
            def list_context_files() -> dict[str, Any]:
                return {
                    "active": _file_summary(context.active_file),
                    "tagged": [_file_summary(item) for item in context.context_files],
                    "attachments": [
                        {
                            "id": item.id,
                            "name": item.name,
                            "mediaType": item.media_type,
                            "size": len(item.content),
                        }
                        for item in context.attachments
                    ],
                }
            return list_context_files

        def read_context_file_tool(context: ToolContext) -> ToolFunction:
            async def read_context_file(file_id: str) -> dict[str, Any]:
                file = next(
                    (item for item in context.context_files if item.id == file_id),
                    None,
                )
                if file_id == "active":
                    file = context.active_file
                if file is None:
                    raise ValueError("The requested file is not in this turn's context.")
                if not context.scope.allows(file.root_index, file.path):
                    # A tagged or active file does not bypass the directory scope.
                    raise ValueError("The requested file is not available in this scope.")
                async with context.database.session() as session:
                    result = await WorkspaceFileService(session).read(
                        context.workspace_uuid, file.root_index, file.path
                    )
                return {**_file_summary(file), "content": result.content}
            return read_context_file

        def read_attachment_tool(context: ToolContext) -> ToolFunction:
            def read_attachment(attachment_id: str) -> dict[str, Any]:
                attachment = next(
                    (item for item in context.attachments if item.id == attachment_id),
                    None,
                )
                if attachment is None:
                    raise ValueError("The requested attachment is not in this turn's context.")
                try:
                    content = attachment.content.removeprefix(b"\xef\xbb\xbf").decode("utf-8")
                except UnicodeDecodeError as error:
                    raise ValueError(
                        "This attachment is binary; only UTF-8 text attachments can be read."
                    ) from error
                return {
                    "id": attachment.id,
                    "name": attachment.name,
                    "mediaType": attachment.media_type,
                    "content": content,
                }
            return read_attachment

        specs = [
            ToolSpec("time", "get_current_time", "Get the current time in an IANA timezone.",
                     plain(get_current_time)),
            ToolSpec("time", "get_current_date", "Get the current date in an IANA timezone.",
                     plain(get_current_date)),
            ToolSpec("time", "convert_timezone", "Convert an ISO timestamp between IANA timezones.",
                     plain(convert_timezone)),
            ToolSpec("time", "list_common_timezones", "List common IANA timezone names.",
                     plain(list_common_timezones)),
            ToolSpec("calculator", "calculate", "Safely evaluate an arithmetic expression.", plain(calculate)),
            ToolSpec("calculator", "convert_units", "Convert between supported compatible units.",
                     plain(convert_units)),
            ToolSpec("calculator", "list_supported_units", "List units supported by convert_units.",
                     plain(list_supported_units)),
            ToolSpec("weather", "get_current_weather", "Get current weather using wttr.in.",
                     plain(get_current_weather)),
            ToolSpec("weather", "get_weather_forecast", "Get up to three forecast days using wttr.in.",
                     plain(get_weather_forecast)),
        ]
        specs.extend(ToolSpec(*entry) for entry in database_tool_entries())
        specs.extend(ToolSpec(*entry) for entry in filesystem_tool_entries())
        specs.extend(ToolSpec(*entry) for entry in web_tool_entries())
        specs.extend([
            ToolSpec(
                "workspace_files",
                "list_context_files",
                "List the active file, # tagged workspace files, and attachments for this turn.",
                list_context_files_tool,
            ),
            ToolSpec(
                "workspace_files",
                "read_context_file",
                "Read a UTF-8 workspace file that is active or # tagged in this turn.",
                read_context_file_tool,
            ),
            ToolSpec(
                "workspace_files",
                "read_attachment",
                "Read a UTF-8 text attachment supplied with this turn.",
                read_attachment_tool,
            ),
            ToolSpec(
                "knowledge",
                "search_knowledge",
                "Search the workspace file tree and indexed file content with BM25. Matches file "
                "paths and names, deterministic summaries and, for files whose content is indexed, "
                "the text. Optionally restrict to a workspace-relative 'directory' or file "
                "'extensions'. Each result says whether the file's content is indexed; when it is "
                "not, use inspect_workspace_file to read it. Sensitive files return names only.",
                search_knowledge_tool,
            ),
            ToolSpec(
                "knowledge",
                "search_knowledge_graph",
                "Search the workspace knowledge graph: the directory tree and the relationships "
                "between files and folders. Returns matching nodes with their connections. "
                "Optionally restrict to a workspace-relative 'directory'.",
                search_knowledge_graph_tool,
            ),
            ToolSpec(
                "knowledge",
                "inspect_workspace_file",
                "Read the text of one workspace file by its workspace-relative path and "
                "'root_index' (as returned by search_knowledge). Large files are returned in "
                "pieces: use 'offset' and 'max_chars' and check 'truncated'. Sensitive files "
                "are never read. Files you inspect often become searchable by content.",
                inspect_workspace_file_tool,
            ),
        ])
        # Only on a machine that can really be controlled (see subconscious_engine.desktop).
        specs.extend(ToolSpec(*entry) for entry in desktop_tool_entries(desktop))
        return specs

_BINARY: dict[type[Any], Callable[[float, float], float]] = {
    ast.Add: operator.add, ast.Sub: operator.sub, ast.Mult: operator.mul,
    ast.Div: operator.truediv, ast.FloorDiv: operator.floordiv,
    ast.Mod: operator.mod, ast.Pow: operator.pow,
}
_UNARY: dict[type[Any], Callable[[float], float]] = {
    ast.UAdd: operator.pos, ast.USub: operator.neg,
}
_UNITS = {
    "m": ("length", 1.0), "km": ("length", 1000.0), "cm": ("length", 0.01),
    "mm": ("length", 0.001), "in": ("length", 0.0254), "ft": ("length", 0.3048),
    "g": ("mass", 1.0), "kg": ("mass", 1000.0), "lb": ("mass", 453.59237),
    "s": ("time", 1.0), "min": ("time", 60.0), "h": ("time", 3600.0),
}


def _evaluate(node: ast.AST) -> float:
    if isinstance(node, ast.Expression):
        return _evaluate(node.body)
    if isinstance(node, ast.Constant) and isinstance(node.value, (int, float)) and not isinstance(node.value, bool):
        return float(node.value)
    if isinstance(node, ast.BinOp) and type(node.op) in _BINARY:
        left, right = _evaluate(node.left), _evaluate(node.right)
        if isinstance(node.op, ast.Pow) and abs(right) > 100:
            raise ValueError("Exponent is too large.")
        return float(_BINARY[type(node.op)](left, right))
    if isinstance(node, ast.UnaryOp) and type(node.op) in _UNARY:
        return float(_UNARY[type(node.op)](_evaluate(node.operand)))
    raise ValueError("Expression contains unsupported syntax.")


def calculate(expression: str) -> str:
    """Safely evaluate arithmetic without names, calls, or attribute access."""
    if len(expression) > 500:
        raise ValueError("Expression is too long.")
    result = _evaluate(ast.parse(expression, mode="eval"))
    if not math.isfinite(result):
        raise ValueError("Result is not finite.")
    return format(result, ".15g")


def convert_units(value: float, from_unit: str, to_unit: str) -> float:
    source, target = _UNITS.get(from_unit.casefold()), _UNITS.get(to_unit.casefold())
    if source is None or target is None or source[0] != target[0]:
        raise ValueError("Units are unknown or incompatible.")
    return value * source[1] / target[1]


def list_supported_units() -> dict[str, list[str]]:
    result: dict[str, list[str]] = {}
    for name, (dimension, _) in _UNITS.items():
        result.setdefault(dimension, []).append(name)
    return result


def get_current_time(timezone: str = "UTC") -> str:
    return datetime.now(ZoneInfo(timezone)).isoformat(timespec="seconds")


def get_current_date(timezone: str = "UTC") -> str:
    return datetime.now(ZoneInfo(timezone)).date().isoformat()


def convert_timezone(timestamp: str, from_timezone: str, to_timezone: str) -> str:
    value = datetime.fromisoformat(timestamp)
    if value.tzinfo is None:
        value = value.replace(tzinfo=ZoneInfo(from_timezone))
    return value.astimezone(ZoneInfo(to_timezone)).isoformat(timespec="seconds")


def list_common_timezones() -> list[str]:
    preferred = ["UTC", "America/New_York", "America/Chicago", "America/Denver",
                 "America/Los_Angeles", "Europe/London", "Europe/Paris", "Asia/Tokyo",
                 "Asia/Shanghai", "Asia/Kolkata", "Australia/Sydney"]
    known = available_timezones()
    return [name for name in preferred if name in known]


async def _weather_data(location: str) -> dict[str, Any]:
    if not location.strip():
        raise ValueError("Location is required.")
    url = f"https://wttr.in/{quote(location.strip(), safe='')}"
    async with httpx.AsyncClient(timeout=10.0, follow_redirects=True) as client:
        response = await client.get(url, params={"format": "j1"})
        response.raise_for_status()
        value = response.json()
    if not isinstance(value, dict):
        raise ValueError("Weather service returned an invalid response.")
    return value


async def get_current_weather(location: str) -> str:
    try:
        value = await _weather_data(location)
        conditions = value.get("current_condition")
        current = conditions[0] if isinstance(conditions, list) and conditions else None
        if not isinstance(current, dict):
            return f"Could not retrieve weather data for '{location}'."
        descriptions = current.get("weatherDesc")
        description = descriptions[0].get("value", "Unknown") \
            if isinstance(descriptions, list) and descriptions and isinstance(descriptions[0], dict) else "Unknown"
        return (f"Weather in {location}:\n"
                f"Temperature: {current.get('temp_C', '?')}°C "
                f"(feels like {current.get('FeelsLikeC', '?')}°C)\n"
                f"Condition: {description}\nHumidity: {current.get('humidity', '?')}%\n"
                f"Wind: {current.get('windspeedKmph', '?')} km/h {current.get('winddir16Point', '?')}\n"
                f"Precipitation: {current.get('precipMM', '?')} mm\n"
                f"Pressure: {current.get('pressure', '?')} mb\n"
                f"Visibility: {current.get('visibility', '?')} km\n"
                f"Cloud cover: {current.get('cloudcover', '?')}%")
    except (httpx.HTTPError, ValueError) as error:
        _LOG.warning("tools.registry.get_current_weather: handled (httpx.HTTPError, ValueError); continuing with fallback", exc_info=True)
        return f"Failed to fetch weather data: {error}"


async def get_weather_forecast(location: str, days: int = 3) -> str:
    days = days if 1 <= days <= 3 else 3
    try:
        value = await _weather_data(location)
        weather = value.get("weather")
        if not isinstance(weather, list) or not weather:
            return f"Could not retrieve forecast data for '{location}'."
        lines = [f"{days}-day forecast for {location}:", ""]
        for index, day in enumerate(weather[:days], start=1):
            if not isinstance(day, dict):
                continue
            hourly = day.get("hourly")
            sample = hourly[0] if isinstance(hourly, list) and hourly and isinstance(hourly[0], dict) else {}
            descriptions = sample.get("weatherDesc")
            condition = descriptions[0].get("value", "Unknown") \
                if isinstance(descriptions, list) and descriptions and isinstance(descriptions[0], dict) else "Unknown"
            lines.extend([f"Day {index} ({day.get('date', 'Unknown date')}):",
                f"  Temperature: {day.get('mintempC', '?')}°C to {day.get('maxtempC', '?')}°C "
                f"(avg {day.get('avgtempC', '?')}°C)", f"  Condition: {condition}",
                f"  Total precipitation: {day.get('totalSnow_cm', '0')} mm",
                f"  Sun hours: {day.get('sunHour', '?')}", f"  UV Index: {day.get('uvIndex', '?')}", ""])
        return "\n".join(lines).rstrip()
    except (httpx.HTTPError, ValueError) as error:
        _LOG.warning("tools.registry.get_weather_forecast: handled (httpx.HTTPError, ValueError); continuing with fallback", exc_info=True)
        return f"Failed to fetch forecast data: {error}"
