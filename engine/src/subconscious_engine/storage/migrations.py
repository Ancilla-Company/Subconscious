"""Numbered, idempotent schema migrations for the engine database.

Fresh databases are built by ``create_all`` and stamped as current. Existing
user databases are backed up (SQLite online backup) before any pending
migration runs. Every migration inspects the live schema first, so re-running
one (for example after an interrupted upgrade) is safe.
"""

from __future__ import annotations

import json
import logging
import sqlite3
from collections.abc import Callable
from datetime import datetime, timezone
from pathlib import Path
from uuid import uuid4

from sqlalchemy import Connection, inspect, text

from .models import Base
_LOG = logging.getLogger(__name__)

_LOGGER = logging.getLogger("uvicorn.error")
MIGRATIONS_TABLE = "schema_migrations"
_ANCHOR_TABLE = "threads"  # present in every database the engine has ever created

Migration = Callable[[Connection], None]


def _columns(connection: Connection, table: str) -> set[str]:
    return {row[1] for row in connection.execute(text(f'PRAGMA table_info("{table}")'))}


def _add_column(connection: Connection, table: str, column: str, ddl: str) -> None:
    if column not in _columns(connection, table):
        connection.execute(text(f'ALTER TABLE "{table}" ADD COLUMN {column} {ddl}'))


def hlc_from_datetime(value: object, counter: int = 0) -> str:
    """Sortable clock text from a stored timestamp (used for pre-sync rows)."""
    moment: datetime | None = None
    if isinstance(value, datetime):
        moment = value
    elif isinstance(value, str):
        try:
            moment = datetime.fromisoformat(value)
        except ValueError:
            _LOG.warning("storage.migrations.hlc_from_datetime: handled ValueError; continuing with fallback", exc_info=True)
            moment = None
    if moment is None:
        moment = datetime.fromtimestamp(0, timezone.utc)
    if moment.tzinfo is None:
        moment = moment.replace(tzinfo=timezone.utc)
    return f"{int(moment.timestamp() * 1000):013d}.{counter:05d}"


def _migration_1_hive_sync(connection: Connection) -> None:
    for table in ("workspaces", "threads", "messages"):
        _add_column(connection, table, "origin_node_id", "TEXT")
        _add_column(connection, table, "hlc", "TEXT")
        _add_column(connection, table, "deleted_at", "DATETIME")
    for table in ("notes", "contacts", "workspace_memory", "todo_items"):
        _add_column(connection, table, "uuid", "TEXT")
        rows = connection.execute(text(f'SELECT id FROM "{table}" WHERE uuid IS NULL OR uuid = \'\'')).all()
        if rows:
            connection.execute(
                text(f'UPDATE "{table}" SET uuid = :uuid WHERE id = :id'),
                [{"uuid": str(uuid4()), "id": row[0]} for row in rows],
            )
        connection.execute(text(f'CREATE UNIQUE INDEX IF NOT EXISTS ix_{table}_uuid ON "{table}" (uuid)'))
    for name in ("sync_log", "sync_state", "sync_pending", "sync_field_clock", "hive_meta", "tasks"):
        Base.metadata.tables[name].create(connection, checkfirst=True)
    # Existing rows: origin stays NULL until a node identity exists; the clock is
    # derived from the row's own timestamps so ordering matches what users saw.
    for table, column in (("workspaces", "updated_at"), ("threads", "updated_at"), ("messages", "created_at")):
        rows = connection.execute(
            text(f'SELECT id, {column} FROM "{table}" WHERE hlc IS NULL')
        ).all()
        if rows:
            connection.execute(
                text(f'UPDATE "{table}" SET hlc = :hlc WHERE id = :id'),
                [{"hlc": hlc_from_datetime(row[1]), "id": row[0]} for row in rows],
            )
    connection.execute(
        text(
            "INSERT OR IGNORE INTO sync_state (id, per_origin_applied, local_seq) "
            "VALUES (1, :empty, 0)"
        ),
        {"empty": json.dumps({})},
    )


def _migration_2_remote_tool_audit(connection: Connection) -> None:
    """Local-only audit table for remote tool calls (webrtc.md section 8); never synced."""
    Base.metadata.tables["remote_tool_audit"].create(connection, checkfirst=True)
    # ``checkfirst`` skips the after_create hook for a table that already exists, so make
    # sure the append-only triggers are there either way.
    for verb in ("UPDATE", "DELETE"):
        connection.execute(text(
            f"CREATE TRIGGER IF NOT EXISTS remote_tool_audit_no_{verb.lower()} "
            f"BEFORE {verb} ON remote_tool_audit "
            "BEGIN SELECT RAISE(ABORT, 'remote_tool_audit is append-only'); END"
        ))


def _unique_column_sets(connection: Connection, table: str) -> set[tuple[str, ...]]:
    found: set[tuple[str, ...]] = set()
    for row in connection.execute(text(f'PRAGMA index_list("{table}")')):
        if row[2]:  # unique
            cols = tuple(r[2] for r in connection.execute(text(f'PRAGMA index_info("{row[1]}")')))
            found.add(cols)
    return found


def _migration_3_app_state_client_scope(connection: Connection) -> None:
    """Legacy ``app_state`` had no ``client`` column; scope is now (key, tag, client)."""
    table = Base.metadata.tables["app_state"]
    if "app_state" not in inspect(connection).get_table_names():
        table.create(connection)
        return
    if "client" in _columns(connection, "app_state") and ("key", "tag", "client") in _unique_column_sets(
        connection, "app_state"
    ):
        return
    # SQLite cannot alter constraints in place: rebuild the table, preserving rows.
    connection.execute(text("DROP TABLE IF EXISTS app_state_old"))
    connection.execute(text("ALTER TABLE app_state RENAME TO app_state_old"))
    # Index names are global in SQLite; drop any left over from the old table.
    for row in connection.execute(text("SELECT name FROM sqlite_master WHERE type='index' AND tbl_name='app_state_old' AND sql IS NOT NULL")).all():
        connection.execute(text(f'DROP INDEX IF EXISTS "{row[0]}"'))
    table.create(connection)
    old_cols = _columns(connection, "app_state_old")
    keep = [c for c in ("id", "key", "value", "tag", "client") if c in old_cols]
    cols = ", ".join(f'"{c}"' for c in keep)
    connection.execute(text(f"INSERT INTO app_state ({cols}) SELECT {cols} FROM app_state_old"))
    connection.execute(text("DROP TABLE app_state_old"))


def _migration_4_tool_registry_config(connection: Connection) -> None:
    """``tool_registry.config_json`` holds command/args/env/cwd for mcp (stdio) and cli tools."""
    if "tool_registry" in inspect(connection).get_table_names():
        _add_column(connection, "tool_registry", "config_json", "TEXT")


def _migration_5_agents(connection: Connection) -> None:
    """``agents``: workspace-scoped or account-wide assistant profiles (local, never synced)."""
    Base.metadata.tables["agents"].create(connection, checkfirst=True)


def _migration_6_message_media(connection: Connection) -> None:
    """``message_media``: files attached to messages (bytes are in the blob store)."""
    Base.metadata.tables["message_media"].create(connection, checkfirst=True)


def _migration_7_plugins(connection: Connection) -> None:
    """``plugins`` and ``plugin_data``: installed web-view plugins and their scoped storage."""
    Base.metadata.tables["plugins"].create(connection, checkfirst=True)
    Base.metadata.tables["plugin_data"].create(connection, checkfirst=True)


def _migration_8_drop_notes(connection: Connection) -> None:
    """Remove the internal ``notes`` table: the agent and GUI use markdown files instead."""
    connection.execute(text("DROP INDEX IF EXISTS ix_notes_uuid"))
    connection.execute(text('DROP TABLE IF EXISTS "notes"'))


def _migration_9_agent_threads(connection: Connection) -> None:
    """Agent-bound threads and authored messages, plus the ``triggers`` table.

    ``threads.agent_uuid``/``kind`` bind a thread to an agent; ``messages.author_agent_uuid``
    records which agent authored a message. All nullable/defaulted, so existing rows keep their
    meaning (human thread, user/assistant author). ``triggers`` runs agents unattended.
    """
    _add_column(connection, "threads", "agent_uuid", "TEXT")
    _add_column(connection, "threads", "kind", "TEXT NOT NULL DEFAULT 'chat'")
    _add_column(connection, "messages", "author_agent_uuid", "TEXT")
    connection.execute(text(
        'CREATE INDEX IF NOT EXISTS ix_threads_agent_uuid ON "threads" (agent_uuid)'))
    Base.metadata.tables["triggers"].create(connection, checkfirst=True)


def _migration_10_message_telemetry(connection: Connection) -> None:
    """``messages`` per-turn telemetry: how long the final answer took and its token usage.

    All nullable, so existing assistant rows keep their meaning (telemetry unknown) and the GUI
    simply omits the footer figures it has no data for.
    """
    _add_column(connection, "messages", "elapsed_ms", "INTEGER")
    _add_column(connection, "messages", "input_tokens", "INTEGER")
    _add_column(connection, "messages", "output_tokens", "INTEGER")
    _add_column(connection, "messages", "total_tokens", "INTEGER")


def _migration_11_agent_graph(connection: Connection) -> None:
    """``agents.graph_config`` (the agent's own workflow graph) and ``agents.skills_config``.

    Both nullable: NULL graph runs the default graph, NULL skills inherits the selection.
    """
    if "agents" in inspect(connection).get_table_names():
        _add_column(connection, "agents", "graph_config", "TEXT")
        _add_column(connection, "agents", "skills_config", "TEXT")


def _migration_12_rag_scopes(connection: Connection) -> None:
    """``rag_scopes``: per-directory RAG/knowledge-graph allowlists on workspaces, agents and
    threads. All nullable: NULL means "no restriction at this layer", so existing rows keep
    their meaning."""
    tables = inspect(connection).get_table_names()
    for table in ("workspaces", "threads", "agents"):
        if table in tables:
            _add_column(connection, table, "rag_scopes", "TEXT")


def _migration_13_connections(connection: Connection) -> None:
    """``connections`` and ``agent_connections`` are new tables; ``create_all`` (run after the
    migrations) creates them, so there is nothing to alter."""
    del connection


def _migration_14_connection_website(connection: Connection) -> None:
    """``connections.website`` (the logo source) for databases that already have the table."""
    if "connections" in inspect(connection).get_table_names():
        _add_column(connection, "connections", "website", "TEXT")


MIGRATIONS: tuple[tuple[int, str, Migration], ...] = (
    (1, "hive_sync", _migration_1_hive_sync),
    (2, "remote_tool_audit", _migration_2_remote_tool_audit),
    (3, "app_state_client_scope", _migration_3_app_state_client_scope),
    (4, "tool_registry_config", _migration_4_tool_registry_config),
    (5, "agents", _migration_5_agents),
    (6, "message_media", _migration_6_message_media),
    (7, "plugins", _migration_7_plugins),
    (8, "drop_notes", _migration_8_drop_notes),
    (9, "agent_threads", _migration_9_agent_threads),
    (10, "message_telemetry", _migration_10_message_telemetry),
    (11, "agent_graph", _migration_11_agent_graph),
    (12, "rag_scopes", _migration_12_rag_scopes),
    (13, "connections", _migration_13_connections),
    (14, "connection_website", _migration_14_connection_website),
)
LATEST_VERSION = MIGRATIONS[-1][0]


def _ensure_table(connection: Connection) -> None:
    connection.execute(
        text(
            f"CREATE TABLE IF NOT EXISTS {MIGRATIONS_TABLE} ("
            "version INTEGER PRIMARY KEY, name TEXT NOT NULL, applied_at TEXT NOT NULL)"
        )
    )


def applied_versions(connection: Connection) -> set[int]:
    if MIGRATIONS_TABLE not in inspect(connection).get_table_names():
        return set()
    return {row[0] for row in connection.execute(text(f"SELECT version FROM {MIGRATIONS_TABLE}"))}


def _record(connection: Connection, version: int, name: str) -> None:
    connection.execute(
        text(
            f"INSERT OR IGNORE INTO {MIGRATIONS_TABLE} (version, name, applied_at) "
            "VALUES (:version, :name, :at)"
        ),
        {"version": version, "name": name, "at": datetime.now(timezone.utc).isoformat()},
    )


def is_fresh(connection: Connection) -> bool:
    return _ANCHOR_TABLE not in inspect(connection).get_table_names()


def pending(connection: Connection) -> list[tuple[int, str, Migration]]:
    done = applied_versions(connection)
    return [item for item in MIGRATIONS if item[0] not in done]


def stamp_fresh(connection: Connection) -> None:
    """Create the full current schema and mark every migration as applied."""
    Base.metadata.create_all(connection)
    _ensure_table(connection)
    connection.execute(
        text("INSERT OR IGNORE INTO sync_state (id, per_origin_applied, local_seq) VALUES (1, '{}', 0)")
    )
    for version, name, _ in MIGRATIONS:
        _record(connection, version, name)


def migrate(connection: Connection) -> list[int]:
    """Apply pending migrations in order; returns the versions applied."""
    _ensure_table(connection)
    applied: list[int] = []
    for version, name, step in pending(connection):
        step(connection)
        _record(connection, version, name)
        applied.append(version)
    Base.metadata.create_all(connection)  # any table a future model adds
    return applied


def schema_drift(connection: Connection) -> list[str]:
    """Model tables/columns missing from the live database (empty when current)."""
    live = set(inspect(connection).get_table_names())
    drift: list[str] = []
    for name, table in Base.metadata.tables.items():
        if name not in live:
            drift.append(f"{name} (table missing)")
            continue
        missing = sorted({c.name for c in table.columns} - _columns(connection, name))
        drift.extend(f"{name}.{column}" for column in missing)
    return drift


def log_schema_drift(connection: Connection) -> list[str]:
    """Startup self-check: log an ERROR listing any drift. Never raises on drift."""
    try:
        drift = schema_drift(connection)
    except Exception:
        _LOGGER.exception("Database schema self-check failed")
        return []
    if drift:
        _LOGGER.error("Database schema drift detected, missing: %s", ", ".join(drift))
    return drift


def backup_database(path: Path) -> Path | None:
    """Copy ``path`` next to itself with SQLite's online backup API."""
    if not path.exists() or path.stat().st_size == 0:
        return None
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%f")
    target = path.with_name(f"{path.name}.bak-{stamp}")
    source = sqlite3.connect(str(path))
    try:
        destination = sqlite3.connect(str(target))
        try:
            source.backup(destination)
        finally:
            destination.close()
    finally:
        source.close()
    _LOGGER.info("Backed up the engine database before migrating.")
    return target
