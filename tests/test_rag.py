import asyncio
import json

import pytest
from sqlalchemy import select

from subconscious_engine.api.schemas import CreateWorkspaceRequest
from subconscious_engine.rag import SidecarStore, WorkspaceAccessScope, WorkspaceIndexer
from subconscious_engine.services.rag_service import RagServiceError, WorkspaceRagService
from subconscious_engine.services.workspaces import WorkspaceService
from subconscious_engine.storage.database import Database
from subconscious_engine.storage.models import Workspace


def run(coro):
    return asyncio.run(coro)


def test_sidecar_documents_chunks_and_readonly_lifecycle(tmp_path):
    assert SidecarStore.open_readonly(tmp_path) is None
    with SidecarStore(tmp_path) as store:
        first_id, chunk_ids = store.replace_document(
            "a.txt", "", 20, 1, "hash-a", [("alpha beta alpha", 1, 1), ("100% under_score", 2, 2, 4)])
        second_id, _ = store.replace_document("b.txt", "", 10, 2, "hash-b", [("beta", 1, 1)])
        stats = store.stats()
        assert (stats["documents"], stats["chunks"]) == (2, 3)
        assert "chunk_vectors" not in stats  # the vector pipeline is gone
        assert store.get_document("a.txt")["chunk_count"] == 2
        assert [row["ordinal"] for row in store.get_chunks(first_id)] == [0, 1]
        assert store.get_chunks(first_id)[1]["token_estimate"] == 4

        same_id, replacement_ids = store.replace_document(
            "a.txt", "src", 3, 3, "new", [("replacement", 4, 4)])
        assert same_id == first_id and replacement_ids != chunk_ids
        assert store.upsert_chunk(first_id, 0, "updated") == replacement_ids[0]
        assert store.get_chunks(first_id)[0]["content"] == "updated"
        store.mark_document_error("broken/file.txt", "x" * 3000)
        assert store.get_document("broken/file.txt")["status"] == "error"
        assert len(store.get_document("broken/file.txt")["error"]) == 2000
        assert store.prune_documents({"a.txt"}) == 2
        assert store.delete_document("missing") is False
        assert store.delete_document("a.txt") is True
        assert store.stats()["chunks"] == 0 and second_id != first_id
    readonly = SidecarStore.open_readonly(tmp_path)
    assert readonly is not None
    readonly.close()
    readonly.close()


def test_graph_storage_and_traversal(tmp_path):
    with SidecarStore(tmp_path) as store:
        document_id, chunk_ids = store.replace_document(
            "facts.txt", "", 10, 1, "hash", [("oranges are fruit", 1, 1)])
        assert store.upsert_node("alice", "Person", {"role": "engineer"}) > 0
        store.upsert_node("bob", "Person", "{\"role\":\"designer\"}")
        store.add_edge("alice", "bob", "KNOWS", {"since": 2020}, document_id, chunk_ids[0])
        graph = store.graph_search("alice", depth=1)
        assert [item["node_id"] for item in graph] == ["alice", "bob"]
        assert graph[0]["score"] == 1.0 and graph[1]["score"] == 0.5
        assert graph[0]["relations"][0]["relationship"] == "KNOWS"
        assert store.graph_search("missing") == []
        assert store.graph_search("") == []


def test_chunking_uses_line_boundaries_and_one_based_ranges():
    assert WorkspaceIndexer.chunk_text("") == []
    chunks = WorkspaceIndexer.chunk_text("a" * 1490 + "\n" + "b" * 20)
    assert [(item[1], item[2]) for item in chunks] == [(1, 1), (2, 2)]
    single = WorkspaceIndexer.chunk_text("one\ntwo\n")
    assert single == [("one\ntwo", 1, 2, single[0][3])]


def test_indexer_requires_an_existing_directory_and_skips_junk(tmp_path):
    with SidecarStore(tmp_path / "other") as store:
        with pytest.raises(NotADirectoryError):
            WorkspaceIndexer(tmp_path / "missing", store=store).refresh_catalog_sync()
    root = tmp_path / "ws"
    (root / ".git").mkdir(parents=True)
    (root / "node_modules").mkdir()
    (root / ".git" / "config").write_text("x", encoding="utf-8")
    (root / "node_modules" / "dep.js").write_text("x", encoding="utf-8")
    (root / "keep.txt").write_text("hello", encoding="utf-8")
    with SidecarStore(root) as store:
        indexer = WorkspaceIndexer(root, store=store)
        indexer.refresh_catalog_sync()
        assert [n["path"] for n in store.list_nodes()] == ["keep.txt"]
        (root / "binary.dat").write_bytes(b"a\0\0\0")
        (root / "large.txt").write_text("x" * 500_001, encoding="utf-8")
        indexer.refresh_catalog_sync()
        assert indexer.index_file_sync("binary.dat") == "skipped"
        assert indexer.index_file_sync("large.txt") == "skipped"
        assert store.get_node("large.txt")["error"] == "More than 500000 characters"
        assert indexer.index_file_sync("gone.txt") == "missing"
        with pytest.raises(ValueError):
            indexer.index_file_sync(".git/config")
        with pytest.raises(ValueError):
            indexer.index_file_sync("../outside.txt")


async def create_workspace(session, name, directories, **extra):
    return await WorkspaceService(session).create(CreateWorkspaceRequest(
        name=name, directories=json.dumps([str(path) for path in directories]), **extra))


def test_service_validates_roots_catalogs_and_combines_results(tmp_path):
    async def scenario():
        first_root = tmp_path / "first"
        second_root = tmp_path / "second"
        first_root.mkdir()
        second_root.mkdir()
        (first_root / "one.txt").write_text("shared alpha", encoding="utf-8")
        (second_root / "two.txt").write_text("shared beta", encoding="utf-8")
        database = Database(tmp_path / "rag-service.db")
        await database.initialize()
        service = WorkspaceRagService()
        try:
            async with database.session() as session:
                created = await create_workspace(session, "RAG", [first_root, second_root])
                summary = await service.index(session, created.uuid)
                assert [item["rootIndex"] for item in summary["roots"]] == [0, 1]
                assert [item["discovered"] for item in summary["roots"]] == [1, 1]
                assert [item["promoted"] for item in summary["roots"]] == [0, 0]
                # Nothing was read yet, so content words find nothing; the file name does.
                assert await service.search(session, created.uuid, "alpha", "bm25", 5) == []
                by_name = await service.search(session, created.uuid, "one", "bm25", 5)
                assert [(r["rootIndex"], r["path"], r["index_state"]) for r in by_name] == [
                    (0, "one.txt", "unindexed")]
                for index in (0, 1):
                    await service.index_files(session, created.uuid, index, [
                        "one.txt" if index == 0 else "two.txt"])
                for mode in ("bm25", "search", "keyword", "vector", "hybrid"):
                    results = await service.search(session, created.uuid, "shared", mode, 2)
                    assert [(r["rootIndex"], r["path"]) for r in results] == [
                        (0, "one.txt"), (1, "two.txt")], mode
                assert len(await service.search(session, created.uuid, "shared", "bm25", 1)) == 1
                with pytest.raises(RagServiceError) as mode_error:
                    await service.search(session, created.uuid, "x", "bad")
                assert mode_error.value.status_code == 400
                with pytest.raises(RagServiceError) as missing:
                    await service.roots(session, "missing")
                assert missing.value.status_code == 404
                with pytest.raises(RagServiceError) as bad_root:
                    await service.index_root(session, created.uuid, 9)
                assert bad_root.value.status_code == 404

                row = await session.scalar(select(Workspace).where(Workspace.uuid == created.uuid))
                row.directories = "not-json"
                await session.commit()
                with pytest.raises(RagServiceError) as malformed:
                    await service.roots(session, created.uuid)
                assert malformed.value.status_code == 400
                row.directories = json.dumps(["relative"])
                await session.commit()
                with pytest.raises(RagServiceError) as invalid:
                    await service.roots(session, created.uuid)
                assert invalid.value.status_code == 400
        finally:
            await database.close()
    run(scenario())


def test_disabled_roots_are_not_cataloged_or_searched(tmp_path):
    async def scenario():
        root = tmp_path / "root"
        root.mkdir()
        (root / "notes.txt").write_text("findable", encoding="utf-8")
        database = Database(tmp_path / "disabled.db")
        await database.initialize()
        service = WorkspaceRagService()
        try:
            async with database.session() as session:
                created = await create_workspace(
                    session, "Off", [root],
                    rag_config=json.dumps({"roots": [{"path": str(root), "enabled": False}]}))
                assert await service.index(session, created.uuid) == {"roots": []}
                with pytest.raises(RagServiceError) as disabled:
                    await service.index_root(session, created.uuid, 0)
                assert disabled.value.status_code == 409
                assert await service.search(session, created.uuid, "notes", "bm25", 5) == []
        finally:
            await database.close()
    run(scenario())


def test_the_workspace_scope_binds_every_caller_and_fails_closed(tmp_path):
    async def scenario():
        root = tmp_path / "root"
        for relative in ("open/a.md", "closed/b.md"):
            (root / relative).parent.mkdir(parents=True, exist_ok=True)
            (root / relative).write_text("shared words", encoding="utf-8")
        database = Database(tmp_path / "scope.db")
        await database.initialize()
        service = WorkspaceRagService()
        try:
            async with database.session() as session:
                created = await create_workspace(
                    session, "Scoped", [root], rag_scopes=json.dumps({"roots": {"0": ["open"]}}))
                assert created.rag_scopes == '{"roots": {"0": ["open"]}}'  # stored canonically
                await service.index(session, created.uuid)
                # The caller passes no scope (a REST client or hive peer); the workspace's applies.
                await service.index_files(session, created.uuid, 0, ["open/a.md"])
                found = await service.search(session, created.uuid, "shared", "bm25", 10)
                assert [r["path"] for r in found] == ["open/a.md"]
                assert [n["path"] for n in await service.tree(session, created.uuid, 0, "")] == [
                    "open"]
                assert [n["path"] for n in await service.tree(session, created.uuid, 0, "open")] == [
                    "open/a.md"]
                with pytest.raises(RagServiceError) as closed:
                    await service.index_files(session, created.uuid, 0, ["closed/b.md"])
                assert closed.value.status_code == 403
                with pytest.raises(RagServiceError):
                    await service.inspect_file(session, created.uuid, 0, "closed/b.md")
                with pytest.raises(RagServiceError):
                    await service.tree(session, created.uuid, 0, "closed")
                # A caller scope can narrow further but not exceed the workspace's.
                wide = WorkspaceAccessScope.of({0: [""]})
                assert [r["path"] for r in await service.search(
                    session, created.uuid, "shared", "bm25", 10, scope=wide)] == ["open/a.md"]

                row = await session.scalar(select(Workspace).where(Workspace.uuid == created.uuid))
                row.rag_scopes = "not json"  # an unreadable policy must not grant access
                await session.commit()
                assert await service.search(session, created.uuid, "shared", "bm25", 10) == []
                with pytest.raises(RagServiceError):
                    await service.inspect_file(session, created.uuid, 0, "open/a.md")
        finally:
            await database.close()
    run(scenario())


def test_inspect_reads_in_pieces_never_reads_secrets_and_drives_promotion(tmp_path):
    async def scenario():
        root = tmp_path / "root"
        root.mkdir()
        (root / "guide.md").write_text("# Guide\nThe quarterly zeppelin plan.\n", encoding="utf-8")
        (root / ".env").write_text("TOKEN=hunter2\n", encoding="utf-8")
        database = Database(tmp_path / "inspect.db")
        await database.initialize()
        service = WorkspaceRagService()
        try:
            async with database.session() as session:
                created = await create_workspace(session, "Inspect", [root])
                await service.index(session, created.uuid)
                assert await service.search(session, created.uuid, "zeppelin", "bm25", 5) == []

                first = await service.inspect_file(
                    session, created.uuid, 0, "guide.md", max_chars=7)
                assert first["content"] == "# Guide" and first["truncated"] is True
                assert first["indexState"] == "unindexed" and first["totalChars"] > 7
                rest = await service.inspect_file(
                    session, created.uuid, 0, "guide.md", offset=7, max_chars=1000)
                assert "zeppelin" in rest["content"] and rest["truncated"] is False

                secret = await service.inspect_file(session, created.uuid, 0, ".env")
                assert secret["sensitive"] is True and "hunter2" not in json.dumps(secret)
                for bad_path, status in (("missing.md", 404), (".subconscious/sidecar.db", 403),
                                         ("../outside.md", 403)):
                    with pytest.raises(RagServiceError) as refused:
                        await service.inspect_file(session, created.uuid, 0, bad_path)
                    assert refused.value.status_code == status, bad_path
                with pytest.raises(RagServiceError) as no_root:
                    await service.inspect_file(session, created.uuid, 5, "guide.md")
                assert no_root.value.status_code == 404

                # Two reads made the file the most demanded one: the next pass indexes it.
                again = await service.index(session, created.uuid)
                assert again["roots"][0]["promoted"] == 1
                found = await service.search(session, created.uuid, "zeppelin", "bm25", 5)
                assert [(r["path"], r["index_state"]) for r in found] == [("guide.md", "indexed")]
        finally:
            await database.close()
    run(scenario())
