#!/usr/bin/env python3
"""Seed the running Subconscious demo engine with fabricated demo data.

Talks to the demo engine over HTTP (http://127.0.0.1:51513) using the fixed
demo token. Creates a demo workspace, a placeholder model configuration, a
couple of agents, several threads with realistic static conversations, and a
sample file for the editor screenshot.

All data is fake and exists only to populate the UI for store screenshots.

Idempotent: existing demo threads/agents in the demo workspace are deleted and
recreated, so re-running produces the same state.

Usage (the demo engine must already be running, e.g. via demo_engine.ps1):
    conda run -n subconscious python scripts/demo_seed.py
"""

from __future__ import annotations

import json
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

BASE = "http://127.0.0.1:51513/api/v1"
TOKEN = "subconscious-demo-token"
WORKSPACE_NAME = "Research"
# A writable folder (inside the demo data dir) for the workspace file root, so
# the Files editor has somewhere to read/write the sample file.
REPO_ROOT = Path(__file__).resolve().parent.parent
# A presentable folder name: it surfaces as the workspace root label in the UI.
FILE_ROOT = REPO_ROOT / "demo" / "engine-data-demo" / "Workspace"


class SeedError(RuntimeError):
    pass


def _request(method: str, path: str, body: dict | None = None, query: dict | None = None) -> object:
    url = f"{BASE}{path}"
    if query:
        url += "?" + urllib.parse.urlencode(query)
    data = json.dumps(body).encode("utf-8") if body is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Authorization", f"Bearer {TOKEN}")
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
            raw = resp.read().decode("utf-8")
            return json.loads(raw) if raw.strip() else None
    except urllib.error.HTTPError as error:
        detail = error.read().decode("utf-8", "replace")
        raise SeedError(f"{method} {path} -> {error.code}: {detail}") from error
    except urllib.error.URLError as error:
        raise SeedError(
            f"Could not reach the demo engine at {BASE}. Is it running? ({error})"
        ) from error


def wait_for_health(timeout: float = 30.0) -> None:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            health = _request("GET", "/health")
            if isinstance(health, dict) and health.get("status") == "ok":
                return
        except SeedError:
            pass
        time.sleep(0.5)
    raise SeedError(f"Demo engine did not become healthy within {timeout:.0f}s.")


def ensure_workspace() -> str:
    workspaces = _request("GET", "/workspaces")
    assert isinstance(workspaces, list)
    for ws in workspaces:
        if ws.get("name") == WORKSPACE_NAME:
            return ws["uuid"]
    FILE_ROOT.mkdir(parents=True, exist_ok=True)
    created = _request(
        "POST",
        "/workspaces",
        {
            "name": WORKSPACE_NAME,
            "description": "Demo workspace for store screenshots.",
            # A single root directory so the Files editor can read/write.
            "directories": json.dumps([str(FILE_ROOT)]),
        },
    )
    assert isinstance(created, dict)
    return created["uuid"]


def ensure_model(workspace_uuid: str) -> str:
    configs = _request("GET", "/model-configurations")
    assert isinstance(configs, list)
    model_id = None
    for cfg in configs:
        if cfg.get("alias") == "Subconscious AI":
            model_id = cfg["id"]
            break
    if model_id is None:
        created = _request(
            "POST",
            "/model-configurations",
            {
                "provider": "anthropic",
                "model": "claude-sonnet-4.5",
                "alias": "Subconscious AI",
                "apiKey": "demo-placeholder-not-a-real-key",
            },
        )
        assert isinstance(created, dict)
        model_id = created["id"]
    # Make the workspace show the model by default. The update endpoint
    # validates against CreateWorkspaceRequest, so the full object (including
    # name and the existing root directories) must be sent, not just the field
    # being changed.
    _request(
        "PUT",
        f"/workspaces/{workspace_uuid}",
        {
            "name": WORKSPACE_NAME,
            "description": "Demo workspace for store screenshots.",
            "directories": json.dumps([str(FILE_ROOT)]),
            "defaultModelId": model_id,
        },
    )
    return model_id


def clear_threads(workspace_uuid: str) -> None:
    threads = _request("GET", f"/workspaces/{workspace_uuid}/threads")
    assert isinstance(threads, list)
    for thread in threads:
        _request("DELETE", f"/threads/{thread['uuid']}")


def clear_agents() -> None:
    agents = _request("GET", "/agents")
    if not isinstance(agents, list):
        return
    for agent in agents:
        _request("DELETE", f"/agents/{agent['uuid']}")


def create_agent(name: str, description: str, instructions: str, model_id: str) -> str:
    created = _request(
        "POST",
        "/agents",
        {
            "name": name,
            "description": description,
            "instructions": instructions,
            "defaultModelId": model_id,
            "enabled": True,
        },
    )
    assert isinstance(created, dict)
    return created["uuid"]


def create_thread(workspace_uuid: str, title: str, model_id: str, messages: list[tuple[str, str]]) -> str:
    thread = _request(
        "POST",
        "/threads",
        {"workspaceUuid": workspace_uuid, "title": title, "defaultModelId": model_id},
    )
    assert isinstance(thread, dict)
    uuid = thread["uuid"]
    for role, content in messages:
        _request("POST", "/messages", {"threadUuid": uuid, "role": role, "content": content})
    return uuid


def seed_file(workspace_uuid: str) -> None:
    FILE_ROOT.mkdir(parents=True, exist_ok=True)
    sample = (
        "# Launch checklist\n\n"
        "A working file the assistant maintains alongside the conversation.\n\n"
        "## This week\n\n"
        "- [x] Draft the store listing copy\n"
        "- [x] Export the promotional tile\n"
        "- [ ] Capture the six store screenshots\n"
        "- [ ] Final review with the team\n\n"
        "## Notes\n\n"
        "> The agent edits this file directly when asked, so the plan and the\n"
        "> chat stay in sync.\n\n"
        "```python\n"
        "def remaining(tasks):\n"
        "    return [t for t in tasks if not t.done]\n"
        "```\n"
    )
    query = {"rootIndex": 0, "path": "launch-checklist.md"}
    try:
        _request(
            "POST",
            f"/workspaces/{workspace_uuid}/files/content",
            {"content": sample},
            query=query,
        )
    except SeedError as error:
        # Already created on a previous run: overwrite it so seeding is idempotent.
        if "409" not in str(error):
            raise
        _request(
            "PUT",
            f"/workspaces/{workspace_uuid}/files/content",
            {"content": sample},
            query=query,
        )


def main() -> int:
    try:
        wait_for_health()
        workspace = ensure_workspace()
        model_id = ensure_model(workspace)

        clear_agents()
        create_agent(
            "Research Assistant",
            "Reads pages and pulls out the facts that matter.",
            "You are a meticulous research assistant. Summarize sources, cite "
            "them, and flag anything uncertain.",
            model_id,
        )
        create_agent(
            "Inbox Drafter",
            "Turns a page or thread into a ready-to-send reply.",
            "You draft concise, friendly email replies from the context the "
            "user provides. Keep a professional tone.",
            model_id,
        )

        clear_threads(workspace)
        # Three conversations for the three full-browser chat screenshots.
        create_thread(
            workspace,
            "Summarize this article",
            model_id,
            [
                ("user", "Summarize the article open in my current tab in five bullet points."),
                ("assistant",
                 "Here's the gist of the page:\n\n"
                 "- **Thesis:** small, local-first agents beat one giant cloud model for everyday tasks.\n"
                 "- **Evidence:** latency and privacy both improve when the model runs next to your data.\n"
                 "- **Tradeoff:** you manage more moving parts, but you own every one of them.\n"
                 "- **Surprise:** the author expects most \"assistants\" to be swarms by 2027.\n"
                 "- **Takeaway:** start by moving one workflow local and measure the difference.\n\n"
                 "Want me to pull the direct quotes behind any of these?"),
                ("user", "Yes, the quote behind the privacy point."),
                ("assistant",
                 "From the third section: \u201cNothing leaves the device unless you ask it to \u2014 "
                 "the network is opt-in, not the default.\u201d That's the line the privacy claim rests on."),
            ],
        )
        create_thread(
            workspace,
            "Compare these two pricing pages",
            model_id,
            [
                ("user", "I've got two pricing pages open. Compare the mid tier on each."),
                ("assistant",
                 "Lining up the two middle plans:\n\n"
                 "| | Plan A \u00b7 Team | Plan B \u00b7 Growth |\n"
                 "|---|---|---|\n"
                 "| Price | $29/user/mo | $25/user/mo |\n"
                 "| Seats | up to 20 | unlimited |\n"
                 "| Support | business hours | 24/5 |\n"
                 "| API access | add-on | included |\n\n"
                 "**Bottom line:** Plan B is cheaper per seat and bundles the API, "
                 "but Plan A's support window may matter if your team is in one timezone."),
                ("user", "Which is better for a 12-person startup that lives in the API?"),
                ("assistant",
                 "Plan B. At 12 seats you'd pay $300/mo vs $348, and the included API "
                 "access alone likely covers the difference. Revisit only if you need "
                 "the extended support hours."),
            ],
        )
        create_thread(
            workspace,
            "Draft a reply to this thread",
            model_id,
            [
                ("user", "Draft a friendly reply to the email on screen, declining the meeting but offering async."),
                ("assistant",
                 "Here's a draft:\n\n"
                 "> Hi Dana,\n>\n"
                 "> Thanks for the invite! I won't be able to make the call this week \u2014 "
                 "my calendar's wall to wall. Could we do this async instead? If you drop "
                 "the three decisions you need from me in a doc, I'll turn them around by "
                 "Thursday.\n>\n"
                 "> Happy to hop on a quick call next week if anything's still open.\n>\n"
                 "> Best,\n> Alex\n\n"
                 "Want it warmer, shorter, or more formal?"),
                ("user", "A touch shorter."),
                ("assistant",
                 "> Hi Dana,\n>\n> Thanks for the invite! I can't make the call this week, "
                 "but I'd love to do this async \u2014 send over the decisions you need and "
                 "I'll have answers by Thursday.\n>\n> Best,\n> Alex"),
            ],
        )
        # A couple of extra threads so the Threads list looks lived-in.
        create_thread(workspace, "Weekly standup notes", model_id,
                      [("user", "Turn my bullet points into standup notes."),
                       ("assistant", "Done \u2014 grouped them into Shipped, In progress, and Blocked.")])
        create_thread(workspace, "Explain this error log", model_id,
                      [("user", "What's causing the stack trace on this page?"),
                       ("assistant", "It's a null reference in the retry handler \u2014 the response "
                        "is read before the connection check. Guard it and the trace goes away.")])

        seed_file(workspace)

        print("Demo data seeded successfully.")
        print(f"  workspace: {WORKSPACE_NAME} ({workspace})")
        return 0
    except SeedError as error:
        print(f"demo_seed: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
