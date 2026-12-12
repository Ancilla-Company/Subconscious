import asyncio
import json

import pytest

from subconscious_engine.api.schemas import CreateWorkspaceRequest
from subconscious_engine.rag import SidecarStore, WorkspaceIndexer
from subconscious_engine.rag.catalog import CATALOG_SCHEMA_VERSION
from subconscious_engine.rag.scope import WorkspaceAccessScope, path_in_prefixes
from subconscious_engine.rag.summaries import kind_for, path_terms, split_identifier, summarize
from subconscious_engine.services.rag_service import RagServiceError, WorkspaceRagService
from subconscious_engine.services.workspaces import WorkspaceService
from subconscious_engine.storage.database import Database

MARKETING = ("business/marketing",)


def run(coro):
    return asyncio.run(coro)


def make_tree(root):
    files = {
        "README.md": "# Project\nOverview of the workspace.\n",
        "business/marketing/plan.md": "# Launch\nNewsletter campaign for the spring launch.\n",
        "business/financials/budget.md": "# Budget\nQuarterly forecast and campaign spend.\n",
        "business/marketing-private/notes.md": "Private campaign notes.\n",
        ".env": "TOKEN=hunter2\n",
    }
    for relative, text in files.items():
        target = root / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text, encoding="utf-8")
    return files


@pytest.fixture
def workspace(tmp_path):
    root = tmp_path / "ws"
    root.mkdir()
    make_tree(root)
    return root


def test_catalog_refresh_builds_tree_without_reading_content(workspace):
    with SidecarStore(workspace) as store:
        indexer = WorkspaceIndexer(workspace, store=store)
        result = indexer.refresh_catalog_sync()
        assert result["added"] >= 8 and result["removed"] == 0
        readme = store.get_node("README.md")
        assert readme["index_state"] == "unindexed" and readme["summary"] is None
        assert store.get_node("business")["node_type"] == "directory"
        assert store.get_node(".env")["index_state"] == "metadata_only"
        assert store.list_documents() == []  # no content was read or chunked
        # Path/name search works before any content is indexed; content search does not.
        by_path = store.catalog_search("plan")
        assert [r["path"] for r in by_path] == ["business/marketing/plan.md"]
        assert by_path[0]["result_type"] == "file" and by_path[0]["content"] == ""
        assert by_path[0]["needs_indexing"] is True
        assert store.catalog_search("newsletter") == []
        # A second scan changes nothing.
        again = indexer.refresh_catalog_sync()
        assert again["added"] == 0 and again["removed"] == 0 and again["stale"] == []


def test_deep_index_makes_content_searchable_with_summary(workspace):
    with SidecarStore(workspace) as store:
        indexer = WorkspaceIndexer(workspace, store=store)
        indexer.refresh_catalog_sync()
        assert indexer.index_file_sync("business/marketing/plan.md") == "indexed"
        hits = store.catalog_search("newsletter")
        assert [h["path"] for h in hits] == ["business/marketing/plan.md"]
        assert hits[0]["index_state"] == "indexed" and hits[0]["result_type"] == "summary"
        assert "newsletter" in hits[0]["content"].lower()
        assert "Launch" in store.get_node("business/marketing/plan.md")["summary"]
        assert store.get_node("business/marketing/plan.md")["summary_source"] == "deterministic"
        assert store.list_documents()[0]["path"] == "business/marketing/plan.md"


def test_sensitive_files_are_catalogued_but_never_read(workspace):
    with SidecarStore(workspace) as store:
        indexer = WorkspaceIndexer(workspace, store=store)
        indexer.refresh_catalog_sync()
        assert indexer.index_file_sync(".env") == "metadata_only"
        assert store.get_node(".env")["summary"] is None
        assert store.catalog_search("hunter2") == []
        hit = store.catalog_search("env")[0]
        assert hit["path"] == ".env" and hit["sensitive"] is True
        assert "deliberately excluded" in hit["content"] and "hunter2" not in json.dumps(hit)
        assert indexer.promote_sync() == (0, 0)


def test_scoped_search_never_returns_paths_outside_the_scope(workspace):
    with SidecarStore(workspace) as store:
        indexer = WorkspaceIndexer(workspace, store=store)
        indexer.refresh_catalog_sync()
        for path in ("business/marketing/plan.md", "business/financials/budget.md",
                     "business/marketing-private/notes.md"):
            indexer.index_file_sync(path)
        everything = {h["path"] for h in store.catalog_search("campaign", prefixes=None)}
        assert everything == {"business/marketing/plan.md", "business/financials/budget.md",
                              "business/marketing-private/notes.md"}
        scoped = store.catalog_search("campaign", prefixes=MARKETING)
        assert [h["path"] for h in scoped] == ["business/marketing/plan.md"]
        assert store.catalog_search("campaign", prefixes=()) == []
        assert store.catalog_search("budget", prefixes=MARKETING) == []
        children = store.list_children("business", prefixes=MARKETING)
        assert [c["path"] for c in children] == ["business/marketing"]
        assert [c["name"] for c in store.list_children("business")] == [
            "financials", "marketing", "marketing-private"]


def test_extension_filter_and_include_unindexed(workspace):
    with SidecarStore(workspace) as store:
        indexer = WorkspaceIndexer(workspace, store=store)
        indexer.refresh_catalog_sync()
        indexer.index_file_sync("business/marketing/plan.md")
        assert store.catalog_search("plan", extensions=["md"])
        assert store.catalog_search("plan", extensions=[".py"]) == []
        assert [h["path"] for h in store.catalog_search("business", include_unindexed=False)
                ] == ["business/marketing/plan.md"]


def test_changed_indexed_files_are_refreshed_and_removed_files_pruned(workspace):
    with SidecarStore(workspace) as store:
        indexer = WorkspaceIndexer(workspace, store=store)
        indexer.refresh_catalog_sync()
        indexer.index_file_sync("business/marketing/plan.md")
        indexer.index_file_sync("README.md")
        (workspace / "business/marketing/plan.md").write_text(
            "# Roadmap\nA much longer revised roadmap for the next quarter.\n", encoding="utf-8")
        (workspace / "README.md").unlink()
        (workspace / "business/marketing/new.md").write_text("fresh file", encoding="utf-8")
        summary = indexer.run_catalog_sync(promote=False)
        assert summary.reindexed == 1 and summary.removed == 1 and summary.discovered == 1
        assert store.get_node("README.md") is None
        assert store.get_node("business/marketing/new.md")["index_state"] == "unindexed"
        assert [h["path"] for h in store.catalog_search("roadmap")] == [
            "business/marketing/plan.md"]
        assert store.catalog_search("newsletter") == []
        assert all(d["path"] != "README.md" for d in store.list_documents())


def test_demand_promotion_indexes_only_used_files_within_budget(workspace):
    with SidecarStore(workspace) as store:
        indexer = WorkspaceIndexer(workspace, store=store)
        indexer.refresh_catalog_sync()
        assert indexer.promote_sync() == (0, 0)  # nothing has been requested yet
        store.record_usage(["business/financials/budget.md"])  # exposure only: priority 1
        store.record_usage(["business/marketing/plan.md"], deep_index=True)  # intent: priority 3
        store.record_usage([".env"], deep_index=True)
        assert [c["path"] for c in store.promotion_candidates(10, 500_000)] == [
            "business/marketing/plan.md", "business/financials/budget.md"]
        assert indexer.promote_sync(max_files=1) == (1, 0)
        assert store.get_node("business/marketing/plan.md")["index_state"] == "indexed"
        assert store.get_node("business/financials/budget.md")["index_state"] == "unindexed"
        assert store.get_node("README.md")["index_state"] == "unindexed"


def test_scoped_refresh_neither_walks_nor_prunes_outside_the_scope(workspace):
    with SidecarStore(workspace) as store:
        indexer = WorkspaceIndexer(workspace, store=store)
        indexer.refresh_catalog_sync()
        (workspace / "business/financials/budget.md").unlink()
        (workspace / "business/marketing/extra.md").write_text("x", encoding="utf-8")
        indexer.refresh_catalog_sync(MARKETING)
        assert store.get_node("business/marketing/extra.md") is not None
        assert store.get_node("business/financials/budget.md") is not None  # untouched


def test_knowledge_graph_projection_and_scoped_traversal(workspace):
    with SidecarStore(workspace) as store:
        indexer = WorkspaceIndexer(workspace, store=store)
        indexer.refresh_catalog_sync()
        # A cross-boundary relationship between marketing and financials.
        store.add_edge("fs:business/marketing/plan.md", "fs:business/financials/budget.md",
                       "REFERENCES")
        full = {n["node_id"] for n in store.graph_search("marketing", depth=2, limit=50)}
        assert "fs:business/financials/budget.md" in full
        scoped = store.graph_search("marketing", depth=3, limit=50, prefixes=MARKETING)
        ids = {n["node_id"] for n in scoped}
        assert ids and all(path_in_prefixes(i[3:], MARKETING) for i in ids)
        assert not any("financials" in i or "private" in i for i in ids)
        relations = [r for n in scoped for r in n["relations"]]
        assert relations and all("financials" not in json.dumps(r) for r in relations)
        assert any(r["relationship"] == "CONTAINS" for r in relations)
        assert store.graph_search("marketing", prefixes=()) == []
        # Nodes without filesystem provenance are invisible to a restricted scope.
        store.upsert_node("alice", "Person")
        assert store.graph_search("alice", prefixes=MARKETING) == []
        assert store.graph_search("alice")[0]["node_id"] == "alice"


def test_vector_leftovers_are_removed_by_migration(tmp_path):
    with SidecarStore(tmp_path) as store:
        store.replace_document("a.txt", "", 1, 1, "h", [("legacy text", 1, 1)])
        store._connection.executescript(
            "CREATE TABLE chunk_vectors (chunk_id INTEGER PRIMARY KEY, vector BLOB);"
            "INSERT INTO chunk_vectors VALUES (1, x'00');"
            "UPDATE chunks SET embedding=x'00';"
            "INSERT INTO metadata (key, value) VALUES ('embedding_signature', 'old'),"
            "('last_indexed_at', '1'), ('keep', 'me');"
            "PRAGMA user_version=2;")
    with SidecarStore(tmp_path) as store:
        tables = {row[0] for row in store._connection.execute(
            "SELECT name FROM sqlite_master WHERE type='table'")}
        assert "chunk_vectors" not in tables
        assert store._connection.execute(
            "SELECT COUNT(*) FROM chunks WHERE embedding IS NOT NULL").fetchone()[0] == 0
        assert store.get_metadata("embedding_signature") is None
        assert store.get_metadata("last_indexed_at") is None
        assert store.get_metadata("keep") == "me"
        assert store.get_document("a.txt")["chunk_count"] == 1


def test_legacy_sidecar_is_migrated_in_place(tmp_path):
    with SidecarStore(tmp_path) as store:
        store.replace_document("a.txt", "", 1, 1, "h", [("legacy text", 1, 1)])
        store._connection.executescript(
            "DROP TABLE search_fts; DROP TABLE file_usage; DROP TABLE tree_nodes;"
            "PRAGMA user_version=0;")
        assert not store.has_catalog()
    with SidecarStore(tmp_path) as store:
        assert store.has_catalog()
        assert store._connection.execute("PRAGMA user_version").fetchone()[0] == \
            CATALOG_SCHEMA_VERSION
        assert store.get_document("a.txt")["chunk_count"] == 1  # old data survives
    readonly = SidecarStore.open_readonly(tmp_path)
    assert readonly is not None and readonly.has_catalog()
    readonly.close()


def test_deterministic_summaries_are_structural_and_bounded():
    python, keywords = summarize("pkg/rag_service.py", (
        '"""Workspace retrieval."""\nimport asyncio\nfrom sqlalchemy import select\n'
        "__all__ = ['WorkspaceRagService']\nclass WorkspaceRagService:\n    pass\n"
        "def run_daily_indexing():\n    pass\ndef _private():\n    pass\n"))
    assert "Workspace retrieval." in python and "WorkspaceRagService" in python
    assert "run_daily_indexing" in python and "_private" not in python
    assert "asyncio" in python and "rag" in keywords.split()
    broken, _ = summarize("bad.py", "def (:\n")
    assert broken.startswith("Python source `bad.py`")  # parse failure falls back safely
    config, config_keywords = summarize(
        "c.json", '{"database": {"password": "hunter2", "host": "x"}, "debug": true}')
    assert "database" in config and "hunter2" not in config  # values are never emitted
    assert "database" in config_keywords.split() and "hunter2" not in config_keywords
    assert len(summarize("big.txt", "word " * 100_000)[0]) <= 1200
    assert split_identifier("WorkspaceRagService") == ["workspace", "rag", "service"]
    assert path_terms("a/rag_service.py").split()[:3] == ["a", "rag", "service"]
    assert kind_for("tests/test_x.py") == "test" and kind_for("docs/a.md") == "documentation"


def test_service_search_is_scope_enforced_for_every_mode(workspace, tmp_path):
    async def scenario():
        database = Database(tmp_path / "svc.db")
        await database.initialize()
        service = WorkspaceRagService()
        try:
            async with database.session() as session:
                created = await WorkspaceService(session).create(CreateWorkspaceRequest(
                    name="Biz", directories=json.dumps([str(workspace)])))
                await service.index(session, created.uuid)
                outcomes = await service.index_files(session, created.uuid, 0, [
                    "business/marketing/plan.md", "business/financials/budget.md"])
                assert {o["state"] for o in outcomes} == {"indexed"}

                scope = WorkspaceAccessScope.of({0: ["business/marketing"]})
                for mode in ("bm25", "hybrid", "keyword", "vector"):
                    results = await service.search(
                        session, created.uuid, "campaign", mode, 10, scope=scope)
                    assert [r["path"] for r in results] == ["business/marketing/plan.md"], mode
                    assert results[0]["rootIndex"] == 0
                narrowed = await service.search(
                    session, created.uuid, "campaign", "bm25", 10,
                    scope=scope, directory="business/financials")
                assert narrowed == []  # a request can narrow a scope but never widen it
                assert await service.search(
                    session, created.uuid, "campaign", "bm25", 10,
                    scope=WorkspaceAccessScope.denied()) == []
                unrestricted = await service.search(session, created.uuid, "campaign", "bm25", 10)
                assert {r["path"] for r in unrestricted} >= {
                    "business/marketing/plan.md", "business/financials/budget.md"}
                only_dir = await service.search(
                    session, created.uuid, "campaign", "bm25", 10, directory="business/financials")
                assert [r["path"] for r in only_dir] == ["business/financials/budget.md"]

                with pytest.raises(RagServiceError) as denied:
                    await service.index_files(
                        session, created.uuid, 0, ["business/financials/budget.md"], scope=scope)
                assert denied.value.status_code == 403
                with pytest.raises(RagServiceError):
                    await service.tree(session, created.uuid, 0, "business/financials", scope=scope)
                tree = await service.tree(session, created.uuid, 0, "business", scope=scope)
                assert [item["path"] for item in tree] == ["business/marketing"]
                top = await service.tree(session, created.uuid, 0, "", scope=scope)
                assert [item["path"] for item in top] == ["business"]  # navigable, nothing else
                assert await service.index_files(
                    session, created.uuid, 0, [], scope=scope) == []
        finally:
            await database.close()
    run(scenario())
