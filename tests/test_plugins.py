"""Plugins: CRUD API, manifest validation, zip/url acquisition (with zip-slip + size caps),
the scoped file route, and the manifest parser."""

import io
import json
import zipfile
from base64 import b64encode

import pytest

from subconscious_engine.services.plugins import (
    MAX_ZIP_ENTRIES,
    PluginError,
    _is_safe_relative,
    _single_root_dir,
    parse_manifest,
)

from test_api import api_client, auth, run

MANIFEST = {
    "schema": 1,
    "id": "com.example.email",
    "name": "Email",
    "version": "1.0.0",
    "description": "Read email",
    "icon": "icon.svg",
    "views": {"context": "context/index.html", "main": "main/index.html"},
    "capabilities": {
        "tools": True,
        "storage": True,
        "oauth": [{"id": "google", "label": "Google"}],
        "network": ["https://api.example.com"],
    },
}


def _zip_bytes(files, *, root=None):
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        for name, content in files.items():
            archive.writestr(f"{root}/{name}" if root else name, content)
    return buffer.getvalue()


def _package_files(manifest=MANIFEST):
    return {
        "plugin.json": json.dumps(manifest),
        "icon.svg": "<svg/>",
        "context/index.html": "<html>context</html>",
        "main/index.html": "<html>main</html>",
    }


def _b64_zip(**kwargs):
    return b64encode(_zip_bytes(_package_files(), **kwargs)).decode("ascii")


# --- manifest parser -------------------------------------------------------------------------


def test_parse_manifest_accepts_valid_and_rejects_bad():
    manifest = parse_manifest(json.dumps(MANIFEST))
    assert manifest.plugin_id == "com.example.email"
    assert manifest.views == {"context": "context/index.html", "main": "main/index.html"}
    assert manifest.capabilities["oauth"] == [{"id": "google", "label": "Google"}]
    assert manifest.capabilities["network"] == ["https://api.example.com"]

    for mutate, fragment in (
        (lambda m: m.update(schema=2), "schema"),
        (lambda m: m.update(id="BAD"), "id"),
        (lambda m: m.update(id="a"), "id"),
        (lambda m: m.update(name=""), "name"),
        (lambda m: m.update(version="not-semver"), "version"),
        (lambda m: m.update(views={}), "at least one view"),
        (lambda m: m.update(views={"context": "../escape.html"}), "unsafe"),
        (lambda m: m.update(views={"nope": "x.html"}), "view slot"),
        (lambda m: m.update(icon="/abs.svg"), "unsafe"),
        (lambda m: m.update(capabilities={"network": ["http://insecure"]}), "https"),
        (lambda m: m.update(capabilities={"oauth": [{"label": "x"}]}), "id"),
    ):
        broken = json.loads(json.dumps(MANIFEST))
        mutate(broken)
        with pytest.raises(PluginError) as excinfo:
            parse_manifest(json.dumps(broken))
        assert fragment in str(excinfo.value), (fragment, excinfo.value)

    with pytest.raises(PluginError):
        parse_manifest("{ not json")
    with pytest.raises(PluginError):
        parse_manifest(b"x" * (32 * 1024 + 1))


def test_safe_relative_and_single_root_helpers():
    assert _is_safe_relative("a/b.html")
    assert not _is_safe_relative("../a")
    assert not _is_safe_relative("/a")
    assert not _is_safe_relative("a\\b")

    nested = zipfile.ZipFile(io.BytesIO(_zip_bytes(_package_files(), root="wrapper"))).infolist()
    assert _single_root_dir(nested) == "wrapper/"
    flat = zipfile.ZipFile(io.BytesIO(_zip_bytes(_package_files()))).infolist()
    assert _single_root_dir(flat) is None


# --- API -------------------------------------------------------------------------------------


def test_plugin_crud_via_zip(tmp_path):
    async def scenario():
        async with api_client(tmp_path) as (client, _):
            created = await client.post(
                "/api/v1/plugins",
                headers=auth(),
                json={"sourceType": "zip", "sourceBase64": _b64_zip()},
            )
            assert created.status_code == 201, created.text
            plugin = created.json()
            assert plugin["pluginId"] == "com.example.email"
            assert plugin["name"] == "Email" and plugin["version"] == "1.0.0"
            assert plugin["valid"] is True and plugin["error"] is None
            assert plugin["views"] == {"context": "context/index.html", "main": "main/index.html"}
            assert plugin["capabilities"]["tools"] is True
            assert created.headers["location"] == f"/api/v1/plugins/{plugin['uuid']}"

            # A second plugin with the same manifest id is rejected.
            duplicate = await client.post(
                "/api/v1/plugins",
                headers=auth(),
                json={"sourceType": "zip", "sourceBase64": _b64_zip()},
            )
            assert duplicate.status_code == 400 and "already installed" in duplicate.json()["error"]

            # The file route serves package files and refuses escapes.
            url = f"/api/v1/plugins/{plugin['uuid']}"
            served = await client.get(f"{url}/file/main/index.html", headers=auth())
            assert served.status_code == 200 and served.text == "<html>main</html>"
            assert "html" in served.headers["content-type"]
            assert (await client.get(f"{url}/file/nope.html", headers=auth())).status_code == 404
            escape = await client.get(f"{url}/file/../api.db", headers=auth())
            assert escape.status_code == 404

            # Disable via update; the row persists.
            disabled = await client.put(url, headers=auth(), json={"enabled": False})
            assert disabled.status_code == 200 and disabled.json()["enabled"] is False

            assert [p["pluginId"] for p in (await client.get("/api/v1/plugins", headers=auth())).json()] == [
                "com.example.email"
            ]
            assert (await client.delete(url, headers=auth())).status_code == 204
            assert (await client.delete(url, headers=auth())).status_code == 404
            assert (await client.get("/api/v1/plugins", headers=auth())).json() == []

    run(scenario())


def test_plugin_zip_rejections(tmp_path):
    async def scenario():
        async with api_client(tmp_path) as (client, _):
            async def post_zip(data):
                return await client.post(
                    "/api/v1/plugins",
                    headers=auth(),
                    json={"sourceType": "zip", "sourceBase64": b64encode(data).decode("ascii")},
                )

            # Missing manifest.
            no_manifest = _zip_bytes({"index.html": "x"})
            assert (await post_zip(no_manifest)).status_code == 400

            # Zip-slip: a member escaping the install dir.
            slip = io.BytesIO()
            with zipfile.ZipFile(slip, "w") as archive:
                archive.writestr("plugin.json", json.dumps(MANIFEST))
                archive.writestr("../evil.txt", "pwned")
            assert (await post_zip(slip.getvalue())).status_code == 400

            # Manifest references a file that is not in the package.
            missing_view = dict(MANIFEST)
            partial = {"plugin.json": json.dumps(missing_view), "icon.svg": "x",
                       "context/index.html": "x"}  # main/index.html absent
            buffer = io.BytesIO()
            with zipfile.ZipFile(buffer, "w") as archive:
                for name, content in partial.items():
                    archive.writestr(name, content)
            rejected = await post_zip(buffer.getvalue())
            assert rejected.status_code == 400 and "missing file" in rejected.json()["error"]

            # Not a zip at all.
            assert (await post_zip(b"not a zip")).status_code == 400
            # Bad base64.
            bad = await client.post(
                "/api/v1/plugins",
                headers=auth(),
                json={"sourceType": "zip", "sourceBase64": "@@@notbase64@@@"},
            )
            assert bad.status_code == 400

            # URL must be https.
            insecure = await client.post(
                "/api/v1/plugins",
                headers=auth(),
                json={"sourceType": "url", "source": "http://example.com/p.zip"},
            )
            assert insecure.status_code == 400 and "https" in insecure.json()["error"]

            # No plugins were actually installed.
            assert (await client.get("/api/v1/plugins", headers=auth())).json() == []

    run(scenario())


def test_plugin_storage_global_and_workspace_scopes(tmp_path):
    async def scenario():
        async with api_client(tmp_path) as (client, _):
            created = await client.post(
                "/api/v1/plugins",
                headers=auth(),
                json={"sourceType": "zip", "sourceBase64": _b64_zip()},
            )
            uuid = created.json()["uuid"]
            data = f"/api/v1/plugins/{uuid}/data"

            # Write a global value and a workspace-scoped one for the same key.
            assert (await client.put(f"{data}?key=token", headers=auth(),
                                     json={"value": "global-v"})).status_code == 204
            assert (await client.put(f"{data}?key=token&workspace=ws1", headers=auth(),
                                     json={"value": "ws1-v"})).status_code == 204

            # A workspace read sees its own value; another workspace falls back to global.
            got = await client.get(f"{data}?key=token&workspace=ws1", headers=auth())
            assert got.json()["value"] == "ws1-v"
            fallback = await client.get(f"{data}?key=token&workspace=ws2", headers=auth())
            assert fallback.json()["value"] == "global-v"
            glob = await client.get(f"{data}?key=token", headers=auth())
            assert glob.json()["value"] == "global-v"

            # Missing key returns null.
            assert (await client.get(f"{data}?key=nope", headers=auth())).json()["value"] is None

            # keys: workspace union vs all-workspaces.
            await client.put(f"{data}?key=onlyws&workspace=ws1", headers=auth(),
                             json={"value": "x"})
            ws1_keys = (await client.get(f"{data}/keys?workspace=ws1", headers=auth())).json()["keys"]
            assert set(ws1_keys) == {"token", "onlyws"}
            ws2_keys = (await client.get(f"{data}/keys?workspace=ws2", headers=auth())).json()["keys"]
            assert set(ws2_keys) == {"token"}  # only the global key
            all_keys = (await client.get(f"{data}/keys?all=true", headers=auth())).json()["keys"]
            assert set(all_keys) == {"token", "onlyws"}

            # Delete the workspace value; the global one remains.
            assert (await client.delete(f"{data}?key=token&workspace=ws1",
                                        headers=auth())).status_code == 204
            after = await client.get(f"{data}?key=token&workspace=ws1", headers=auth())
            assert after.json()["value"] == "global-v"
            assert (await client.delete(f"{data}?key=token&workspace=ws1",
                                        headers=auth())).status_code == 404

    run(scenario())


def test_plugin_storage_requires_capability(tmp_path):
    manifest = json.loads(json.dumps(MANIFEST))
    manifest["capabilities"] = {}  # storage not requested

    async def scenario():
        async with api_client(tmp_path) as (client, _):
            created = await client.post(
                "/api/v1/plugins",
                headers=auth(),
                json={
                    "sourceType": "zip",
                    "sourceBase64": b64encode(_zip_bytes(_package_files(manifest))).decode("ascii"),
                },
            )
            uuid = created.json()["uuid"]
            denied = await client.put(
                f"/api/v1/plugins/{uuid}/data?key=k",
                headers=auth(),
                json={"value": "v"},
            )
            assert denied.status_code == 403 and "storage" in denied.json()["error"]

    run(scenario())


def test_plugin_folder_source(tmp_path):
    folder = tmp_path / "pkg"
    (folder / "context").mkdir(parents=True)
    (folder / "main").mkdir(parents=True)
    (folder / "plugin.json").write_text(json.dumps(MANIFEST), encoding="utf-8")
    (folder / "icon.svg").write_text("<svg/>", encoding="utf-8")
    (folder / "context" / "index.html").write_text("c", encoding="utf-8")
    (folder / "main" / "index.html").write_text("m", encoding="utf-8")

    async def scenario():
        async with api_client(tmp_path) as (client, _):
            created = await client.post(
                "/api/v1/plugins",
                headers=auth(),
                json={"sourceType": "folder", "source": str(folder)},
            )
            assert created.status_code == 201, created.text
            plugin = created.json()
            assert plugin["source"] == str(folder) and plugin["valid"] is True

            # Deleting a folder-source plugin must NOT delete the user's folder.
            assert (await client.delete(f"/api/v1/plugins/{plugin['uuid']}", headers=auth())).status_code == 204
            assert folder.is_dir() and (folder / "plugin.json").is_file()

            missing = await client.post(
                "/api/v1/plugins",
                headers=auth(),
                json={"sourceType": "folder", "source": str(tmp_path / "nope")},
            )
            assert missing.status_code == 400 and "not found" in missing.json()["error"]

    run(scenario())
