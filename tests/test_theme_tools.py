"""Custom app themes: colour validation, contrast checks and the assistant's theme tools."""
from subconscious_engine.approval import (
    ApprovalConfig, can_remember, classify_operation, is_platform_read_tool)
from subconscious_engine.services import ui_themes
from subconscious_engine.services.theme_tools import (
    THEME_APPLY, THEME_BORDERS, THEMES_CHANGED, ThemeTools)

from test_api import api_client, run

ALLOW_ALL = ApprovalConfig(create=False, read=False, update=False, delete=False)


def test_parse_color_accepts_only_hex_codes():
    assert ui_themes.parse_color("#1a73e8") == ("#1A73E8", None)
    assert ui_themes.parse_color(" #801A73E8 ") == ("#801A73E8", None)
    for bad in ("1A73E8", "#12345", "#GGGGGG", "red", "", None, 12, "#1A73E8FF00"):
        code, problem = ui_themes.parse_color(bad)
        assert code is None and "#RRGGBB" in problem


def test_normalize_colors_names_every_problem_and_accepts_role_spellings():
    colors, problems = ui_themes.normalize_colors(
        {"primary": "#112233", "on_surface": "#000000", "Surface-Container": "#EEEEEE",
         "nonsense": "#000000", "error": "oops"})
    assert colors == {"primary": "#112233", "onSurface": "#000000", "surfaceContainer": "#EEEEEE"}
    assert len(problems) == 2
    assert any("nonsense" in p for p in problems) and any(p.startswith("error:") for p in problems)
    assert ui_themes.normalize_colors(None) == ({}, [])
    assert ui_themes.normalize_colors(["#000000"])[1]


def test_contrast_ratio_and_warnings():
    assert round(ui_themes.contrast_ratio("#000000", "#FFFFFF"), 1) == 21.0
    assert round(ui_themes.contrast_ratio("#777777", "#FFFFFF"), 1) == 4.5
    # A translucent background is judged over the base surface.
    assert ui_themes.contrast_ratio("#000000", "#00000000", base="#FFFFFF") > 20

    warnings, errors = ui_themes.check_contrast({"primary": "#4488FF", "onPrimary": "#FFFFFF"}, "light")
    assert errors == [] and len(warnings) == 1 and "onPrimary" in warnings[0] and "4.5:1" in warnings[0]
    warnings, errors = ui_themes.check_contrast({"surface": "#FFFFFF", "onSurface": "#F4F4F4"}, "light")
    assert errors and "unreadable" in errors[0]
    # One side missing: onSurface is judged against the surface the app will derive.
    _, errors = ui_themes.check_contrast({"onSurface": "#FFFFFF"}, "light")
    assert errors
    assert ui_themes.check_contrast({"onSurface": "#FFFFFF"}, "dark") == ([], [])
    assert ui_themes.check_contrast({"primary": "#4488FF"}, "light") == ([], [])
    warnings, _ = ui_themes.check_contrast({"outline": "#EEEEEE", "surface": "#FFFFFF"}, "light")
    assert any("outline" in w for w in warnings)


def test_names_and_ids():
    assert ui_themes.clean_name("  Ocean  ") == ("Ocean", None)
    assert ui_themes.clean_name("blue")[1] and ui_themes.clean_name("")[1] and ui_themes.clean_name("x" * 61)[1]
    assert ui_themes.unique_id("My Theme!", set()) == "my-theme"
    assert ui_themes.unique_id("My Theme", {"my-theme", "my-theme-2"}) == "my-theme-3"
    assert ui_themes.unique_id("!!!", set()) == "theme"
    assert ui_themes.clean_brightness("Dark") == ("dark", None)
    assert ui_themes.clean_brightness("grey")[1]


def test_parse_stored_drops_malformed_entries():
    assert ui_themes.parse_stored(None) == [] and ui_themes.parse_stored("{") == []
    stored = ('{"themes":[{"id":"a","name":"A","brightness":"dark","showBorders":false,'
              '"colors":{"primary":"#112233","bad":"x"}},{"name":"no id"},3]}')
    assert ui_themes.parse_stored(stored) == [
        {"id": "a", "name": "A", "brightness": "dark", "showBorders": False,
         "colors": {"primary": "#112233"}}]


def test_theme_tool_policy():
    assert is_platform_read_tool("theme_list") and is_platform_read_tool("theme_get")
    assert not is_platform_read_tool("theme_delete")
    assert classify_operation("theme_apply") == "update" and classify_operation("theme_delete") == "delete"
    strict = ApprovalConfig()
    # Saving follows the (strict) policy; applying, borders and reading never ask.
    tools = {t.name: t for t in ThemeTools(None).tools(strict)}
    assert sorted(tools) == ["theme_apply", "theme_create", "theme_delete", "theme_get", "theme_list",
                             "theme_set_borders", "theme_update"]
    assert {n: t.requires_approval for n, t in tools.items()} == {
        "theme_list": False, "theme_get": False, "theme_create": True, "theme_update": True,
        "theme_apply": False, "theme_set_borders": False, "theme_delete": True}
    relaxed = {t.name: t.requires_approval for t in ThemeTools(None).tools(ALLOW_ALL)}
    assert not any(relaxed.values())
    # Nothing is forced, so "always allow" can be remembered for every theme tool.
    assert all(can_remember(name) for name in tools)
    assert "theme_apply" not in {t.name for t in ThemeTools(None).tools(strict, reserved={"theme_apply"})}


def test_theme_tools_create_update_apply_delete(tmp_path):
    async def scenario():
        async with api_client(tmp_path) as (_, app):
            sent = []

            async def send(frame, data, client_id):
                sent.append((frame, data, client_id))
                return client_id != "gone"

            toolset = ThemeTools(app.state.database, send)
            tools = {t.name: t.function for t in toolset.tools(ALLOW_ALL, client_id="web-1")}

            listed = await tools["theme_list"]()
            assert listed["ok"] and listed["custom"] == [] and "Blue" in listed["builtIn"]
            assert "primary" in listed["roles"]["accent"]

            # Bad input comes back as text, never an exception.
            bad = await tools["theme_create"]("Ocean", "grey", {"primary": "blue", "nope": "#000000"})
            assert bad["ok"] is False and len(bad["problems"]) == 3
            assert (await tools["theme_create"]("", "light", {}))["ok"] is False
            assert (await tools["theme_create"]("Blue"))["ok"] is False  # built-in name
            unreadable = await tools["theme_create"](
                "Faint", "light", {"surface": "#FFFFFF", "onSurface": "#F8F8F8"})
            assert unreadable["ok"] is False and "unreadable" in unreadable["error"]
            assert (await tools["theme_list"]())["custom"] == [] and sent == []

            made = await tools["theme_create"](
                "Ocean", "dark", {"primary": "#2255AA", "on_primary": "#6688CC", "surface": "#0B1622"},
                show_borders=False)
            assert made["ok"] and made["id"] == "ocean"
            assert len(made["warnings"]) == 1 and "onPrimary" in made["warnings"][0]
            assert sent == [(THEMES_CHANGED, {}, None)]
            assert (await tools["theme_create"]("ocean"))["ok"] is False  # same name twice

            shown = await tools["theme_get"]("OCEAN")
            assert shown["brightness"] == "dark" and shown["showBorders"] is False
            assert shown["colors"] == {"primary": "#2255AA", "onPrimary": "#6688CC", "surface": "#0B1622"}
            assert (await tools["theme_get"]("nobody"))["ok"] is False

            assert (await tools["theme_update"]("ocean"))["ok"] is False  # nothing to change
            fixed = await tools["theme_update"]("ocean", colors={"onPrimary": "#FFFFFF", "surface": None})
            assert fixed["ok"] and fixed["warnings"] == []
            shown = await tools["theme_get"]("ocean")
            assert shown["colors"] == {"primary": "#2255AA", "onPrimary": "#FFFFFF"}
            replaced = await tools["theme_update"](
                "ocean", name="Deep Sea", brightness="light", colors={"primary": "#112233"},
                replace_colors=True, show_borders=True)
            assert replaced == {"ok": True, "id": "ocean", "name": "Deep Sea", "warnings": []}  # the id stays
            shown = await tools["theme_get"]("deep sea")
            assert shown["colors"] == {"primary": "#112233"} and shown["showBorders"] is True
            assert (await tools["theme_update"]("ocean", colors={"primary": "#12"}))["ok"] is False
            assert (await tools["theme_update"]("ocean", brightness="x"))["ok"] is False

            # Applying: custom by id or name, built-in by name, to the calling client only.
            sent.clear()
            assert await tools["theme_apply"]("Deep Sea") == {"ok": True, "applied": "Deep Sea"}
            assert await tools["theme_apply"]("blue") == {"ok": True, "applied": "Blue"}
            assert sent == [(THEME_APPLY, {"theme": "custom:ocean"}, "web-1"),
                            (THEME_APPLY, {"theme": "Blue"}, "web-1")]
            missing = await tools["theme_apply"]("nope")
            assert missing["ok"] is False and "Built-in themes" in missing["error"]

            # Borders: global switch for this window, or saved in one theme.
            sent.clear()
            assert (await tools["theme_set_borders"](False))["borders"] == "hidden"
            assert (await tools["theme_set_borders"](None))["borders"] == "follow the theme"
            assert sent == [(THEME_BORDERS, {"show": False}, "web-1"),
                            (THEME_BORDERS, {"show": None}, "web-1")]
            assert (await tools["theme_set_borders"](False, "ocean"))["ok"]
            assert (await tools["theme_get"]("ocean"))["showBorders"] is False
            assert (await tools["theme_set_borders"](None, "ocean"))["ok"] is False

            removed = await tools["theme_delete"]("ocean")
            assert removed["ok"] and removed["removed"] == "Deep Sea"
            assert (await tools["theme_delete"]("ocean"))["ok"] is False
            assert (await tools["theme_list"]())["custom"] == []

            # No app window to show it: an error result, not an exception.
            no_window = {t.name: t.function for t in toolset.tools(ALLOW_ALL, client_id="gone")}
            assert (await no_window["theme_apply"]("blue"))["ok"] is False
            assert (await no_window["theme_set_borders"](True))["ok"] is False
    run(scenario())


def test_theme_tools_survive_a_failing_sender_and_a_broken_store(tmp_path):
    async def scenario():
        async with api_client(tmp_path) as (_, app):
            async def explode(frame, data, client_id):
                raise RuntimeError("socket closed")

            tools = {t.name: t.function for t in ThemeTools(app.state.database, explode).tools(ALLOW_ALL)}
            made = await tools["theme_create"]("Calm", "light", {"primary": "#336699"})
            assert made["ok"]  # saved even though nobody could be told
            assert (await tools["theme_apply"]("calm"))["ok"] is False

            broken = {t.name: t.function for t in ThemeTools(object()).tools(ALLOW_ALL)}
            for call in (broken["theme_list"](), broken["theme_get"]("x"), broken["theme_create"]("Z"),
                         broken["theme_delete"]("z"), broken["theme_apply"]("z")):
                assert (await call)["ok"] is False
    run(scenario())
