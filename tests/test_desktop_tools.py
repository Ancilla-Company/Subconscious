import asyncio
import json

from pydantic_ai import ToolReturn

from subconscious_engine.approval import ApprovalConfig, can_remember
from subconscious_engine.desktop import build_desktop_service, interactive_session
from subconscious_engine.desktop.platform.fake import FakeBackend
from subconscious_engine.desktop.service import DesktopService
from subconscious_engine.desktop.session import SessionManager
from subconscious_engine.desktop.tools import DESKTOP_TOOL_NAMES, desktop_tool_entries
from subconscious_engine.media.tool_media import MediaPolicy
from subconscious_engine.services.rag_service import WorkspaceRagService
from subconscious_engine.tools.registry import ToolContext, ToolRegistry


def service(**options):
    return DesktopService(FakeBackend(**options), SessionManager(), sleep=lambda _: None)


def context(**kwargs):
    return ToolContext(WorkspaceRagService(), object(), "workspace", principal="thread:a",
                       principal_label="The assistant", **kwargs)


def tools_by_name(registry, ctx, approval=None):
    tools = registry.tools_for_config(None, ctx, approval or ApprovalConfig())
    return {tool.name: tool for tool in tools}


def test_a_machine_that_cannot_be_controlled_offers_no_desktop_tools():
    assert desktop_tool_entries(None) == []
    assert "desktop" not in ToolRegistry().catalog()
    assert desktop_tool_entries(service(input=False)) == []
    assert desktop_tool_entries(service(accessibility=False, screenshot=False)) == []


def test_the_tools_offered_follow_what_the_platform_really_supports():
    names = {entry[1] for entry in desktop_tool_entries(service())}
    assert names == set(DESKTOP_TOOL_NAMES)
    limited = {entry[1] for entry in desktop_tool_entries(service(windows=False))}
    assert "desktop_list_windows" not in limited and "desktop_focus_window" not in limited
    assert "desktop_click" in limited


def test_requesting_control_always_asks_and_the_rest_rides_on_that_approval():
    registry = ToolRegistry(desktop=service())
    allow_everything = ApprovalConfig(create="allow", read="allow", update="allow", delete="allow")
    tools = tools_by_name(registry, context(), allow_everything)
    assert tools["desktop_request_control"].requires_approval is True
    assert can_remember("desktop_request_control") is False
    for name in ("desktop_observe", "desktop_click", "desktop_type", "desktop_key", "desktop_wait"):
        assert tools[name].requires_approval is False  # gated by the session instead
    ask_everything = ApprovalConfig()
    gated = tools_by_name(registry, context(), ask_everything)
    assert gated["desktop_request_control"].requires_approval is True
    assert gated["desktop_click"].requires_approval is False


def test_a_user_can_still_turn_desktop_tools_off_by_group_or_by_name():
    registry = ToolRegistry(desktop=service())
    off = json.dumps({"builtin": {"desktop": {"enabled": False}}})
    assert not [t for t in registry.tools_for_config(off, context(), ApprovalConfig()) if t.name.startswith("desktop_")]
    one = json.dumps({"builtin": {"desktop": {"tools": {"desktop_drag": False}}}})
    names = {t.name for t in registry.tools_for_config(one, context(), ApprovalConfig())}
    assert "desktop_drag" not in names and "desktop_click" in names


def test_an_unattended_run_never_gets_to_control_the_screen():
    registry = ToolRegistry(desktop=service())
    unattended = tools_by_name(registry, context(unattended=True))
    assert not [name for name in unattended if name.startswith("desktop_")]
    assert "get_current_time" in unattended  # everything else is unaffected


def test_tool_schemas_describe_their_arguments_for_the_model():
    registry = ToolRegistry(desktop=service())
    tools = tools_by_name(registry, context())
    schema = tools["desktop_click"].function_schema.json_schema
    assert set(schema["properties"]) == {"ref", "x", "y", "button", "clicks", "observe"}
    assert schema["properties"]["button"]["enum"] == ["left", "right", "middle"]
    assert "Click an element" in tools["desktop_click"].description
    assert "reason" in tools["desktop_request_control"].function_schema.json_schema["required"]
    assert "latest observation" in schema["properties"]["ref"]["description"]
    assert tools["desktop_observe"].function_schema.json_schema["properties"]["mode"]["enum"][0] == "auto"


def test_the_whole_flow_through_the_registry_attaches_the_screenshot_only_for_vision():
    for policy, expects_image in ((MediaPolicy(vision=True), True), (MediaPolicy(), False)):
        registry = ToolRegistry(desktop=service())
        tools = tools_by_name(registry, context(media=policy))
        granted = asyncio.run(tools["desktop_request_control"].function(reason="Test"))
        assert granted["ok"] is True
        result = asyncio.run(tools["desktop_observe"].function())
        assert isinstance(result, ToolReturn) == expects_image
        body = result.return_value if expects_image else result
        assert body["ok"] is True and "tree" in body
        assert "base64" not in json.dumps(body, default=str)


def test_a_caller_with_no_identity_cannot_open_a_session():
    registry = ToolRegistry(desktop=service())
    anonymous = ToolContext(WorkspaceRagService(), object(), "workspace")
    tools = tools_by_name(registry, anonymous)
    result = asyncio.run(tools["desktop_request_control"].function(reason="x"))
    assert result["ok"] is False and result["error"] == "unsupported"


def test_servers_and_services_are_not_offered_desktop_control():
    assert interactive_session("linux", {})[0] is False
    assert interactive_session("linux", {"DISPLAY": ":0"})[0] is True
    assert interactive_session("linux", {"DISPLAY": ":0", "XDG_SESSION_TYPE": "wayland"})[0] is False
    assert interactive_session("linux", {"WAYLAND_DISPLAY": "wayland-0"})[0] is False
    assert interactive_session("darwin", {"SSH_CONNECTION": "1.2.3.4 22"})[0] is False
    assert interactive_session("darwin", {})[0] is True
    assert build_desktop_service(platform="linux", environ={}) is None
    assert build_desktop_service(platform="win32", environ={"SUBCONSCIOUS_DESKTOP_CONTROL": "off"}) is None
