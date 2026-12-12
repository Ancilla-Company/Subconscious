import sqlite3

import pytest

from subconscious_engine.rag.scope import (
    ScopeError,
    WorkspaceAccessScope,
    normalize_prefix,
    resolve_effective_scope,
)


def test_normalize_prefix_accepts_canonical_and_rejects_unsafe_paths():
    assert normalize_prefix("business\\marketing/") == "business/marketing"
    assert normalize_prefix("") == "" and normalize_prefix(None) == "" and normalize_prefix("/") == ""
    for bad in ("../x", "a/../b", "a//b", "a/./b", "C:/x", "/abs/path"):
        with pytest.raises(ScopeError):
            normalize_prefix(bad)


def test_allows_is_component_aware():
    scope = WorkspaceAccessScope.of({0: ["business/marketing"]})
    assert scope.allows(0, "business/marketing")
    assert scope.allows(0, "business/marketing/q1/plan.md")
    assert not scope.allows(0, "business/marketing-private/x.md")
    assert not scope.allows(0, "business/financials/x.md")
    assert not scope.allows(0, "business")
    assert not scope.allows(1, "business/marketing/x.md")  # unlisted root is denied
    assert not scope.allows(0, "../business/marketing/x.md")


def test_unrestricted_denied_and_whole_root():
    assert WorkspaceAccessScope.unrestricted().allows(5, "anything/at/all")
    assert not WorkspaceAccessScope.denied().root_allowed(0)
    whole = WorkspaceAccessScope.of({0: [""]})
    assert whole.allowed_prefixes(0) is None and whole.allows(0, "a/b")


def test_intersect_only_narrows():
    workspace = WorkspaceAccessScope.of({0: ["business"], 1: ["assets"]})
    agent = WorkspaceAccessScope.of({0: ["business/marketing", "elsewhere"]})
    effective = workspace.intersect(agent)
    assert effective.allowed_prefixes(0) == ("business/marketing",)
    assert not effective.root_allowed(1)
    assert workspace.intersect(None) is workspace
    assert WorkspaceAccessScope.unrestricted().intersect(agent) == agent
    # A narrower layer can never be widened by a broader one.
    broader = WorkspaceAccessScope.of({0: ["business"]})
    assert agent.intersect(broader).allowed_prefixes(0) == ("business/marketing",)


def test_narrow_never_widens():
    scope = WorkspaceAccessScope.of({0: ["business/marketing"]})
    assert scope.narrow(0, "business/marketing/q1") == ("business/marketing/q1",)
    assert scope.narrow(0, "business") == ("business/marketing",)
    assert scope.narrow(0, "business/financials") == ()
    assert scope.narrow(0, None) == ("business/marketing",)
    assert WorkspaceAccessScope.unrestricted().narrow(0, "a/b") == ("a/b",)


def test_assert_allowed_does_not_leak_other_paths():
    scope = WorkspaceAccessScope.of({0: ["business/marketing"]})
    assert scope.assert_allowed(0, "business/marketing/a.md") == "business/marketing/a.md"
    with pytest.raises(PermissionError) as denied:
        scope.assert_allowed(0, "business/financials/secret.md")
    assert "financials" not in str(denied.value)


def test_from_json_and_layer_resolution():
    assert WorkspaceAccessScope.from_json(None) is None
    assert WorkspaceAccessScope.from_json("{}") is None  # no 'roots' key: inherit
    assert WorkspaceAccessScope.from_json('{"roots": {}}').roots == {}  # explicit deny
    for bad in ("not json", "[]", '{"roots": []}', '{"roots": {"x": []}}',
                '{"roots": {"0": "a"}}', '{"roots": {"0": ["../a"]}}'):
        with pytest.raises(ScopeError):
            WorkspaceAccessScope.from_json(bad)
    workspace = '{"roots": {"0": ["business"]}}'
    agent = '{"roots": {"0": ["business/marketing"]}}'
    effective = resolve_effective_scope(workspace, agent, None)
    assert effective.allowed_prefixes(0) == ("business/marketing",)
    assert resolve_effective_scope(None, None).is_unrestricted
    round_trip = WorkspaceAccessScope.from_json(effective.to_json())
    assert round_trip == effective


def test_sql_predicate_is_component_safe_case_sensitive_and_wildcard_free():
    scope = WorkspaceAccessScope.unrestricted()
    connection = sqlite3.connect(":memory:")
    connection.execute("CREATE TABLE t (path TEXT)")
    paths = [
        "business/marketing/a.md", "business/marketing", "business/marketing-private/b.md",
        "business/financials/c.md", "100%_odd/x.md", "100xyodd/x.md",
        "Business/Marketing/upper.md",
    ]
    connection.executemany("INSERT INTO t VALUES (?)", [(p,) for p in paths])

    def select(prefixes):
        sql, params = scope.sql_predicate("path", prefixes)
        return sorted(r[0] for r in connection.execute(f"SELECT path FROM t WHERE {sql}", params))

    assert select(("business/marketing",)) == ["business/marketing", "business/marketing/a.md"]
    assert select(("100%_odd",)) == ["100%_odd/x.md"]
    assert select(()) == []
    assert len(select(None)) == len(paths)
