"""Client-scoped app-state settings service."""

from __future__ import annotations

import builtins
import logging
import re
from typing import Any

from sqlalchemy import delete as sql_delete, select
from sqlalchemy.ext.asyncio import AsyncSession

from subconscious_engine.api.extra_schemas import AppStateSettingDto
from subconscious_engine.storage.models import AppState

_LOG = logging.getLogger(__name__)

class SettingsService:
    def __init__(self, session: AsyncSession) -> None:
        self.session = session

    async def list(self, key: str | None, tag: str | None, client: str | None) -> list[AppStateSettingDto]:
        query = select(AppState)
        if key is not None:
            query = query.where(AppState.key == key)
        if tag is not None:
            query = query.where(AppState.tag == tag)
        if client is not None:
            query = query.where(AppState.client == client)
        rows = (await self.session.scalars(query.order_by(AppState.id))).all()
        return [AppStateSettingDto.model_validate(row, from_attributes=True) for row in rows]

    async def upsert(self, settings: builtins.list[AppStateSettingDto]) -> None:
        for setting in settings:
            query = select(AppState).where(AppState.key == setting.key,
                                           AppState.tag.is_(setting.tag) if setting.tag is None else AppState.tag == setting.tag,
                                           AppState.client.is_(setting.client) if setting.client is None else AppState.client == setting.client)
            row = await self.session.scalar(query)
            if row is None:
                self.session.add(AppState(**setting.model_dump(by_alias=False)))
            else:
                row.value = setting.value
        await self.session.commit()

    async def delete(self, key: str | None, tag: str | None, client: str | None) -> int:
        """Delete the rows ``list`` would return for the same filters."""
        statement = sql_delete(AppState)
        if key is not None:
            statement = statement.where(AppState.key == key)
        if tag is not None:
            statement = statement.where(AppState.tag == tag)
        if client is not None:
            statement = statement.where(AppState.client == client)
        result = await self.session.execute(statement)
        await self.session.commit()
        return result.rowcount or 0


_LANGUAGE_TAG = re.compile(r"^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8}){0,3}$")


def language_instruction(tag: str | None) -> str | None:
    """The system-prompt line asking for replies in the user's language, or None.

    ``tag`` is the BCP 47 tag of the engine-wide language (None for English, the built-in
    language; see :func:`read_reply_language`). Anything that is not a plain language tag is ignored,
    so a setting can never inject text into the prompt.
    """
    value = (tag or "").strip()
    if not _LANGUAGE_TAG.match(value) or value.split("-")[0].lower() == "en":
        return None
    return (f"The user's interface language is {value}. Reply in that language unless the user "
            "writes in another one. Tool names, file paths and code stay as they are.")


async def read_language_setting(database: Any) -> str:
    """The engine-wide ``language`` setting (``system``, ``en`` or a pack code).

    Only the row with no client and no tag counts; rows the old client-scoped setting left
    behind are ignored. Missing, unreadable or invalid values mean ``system``. Never raises.
    """
    from subconscious_engine.services.locales import LANGUAGE_SETTING, SYSTEM_LANGUAGE, valid_setting

    try:
        async with database.session() as session:
            row = await session.scalar(select(AppState).where(
                AppState.key == LANGUAGE_SETTING, AppState.tag.is_(None), AppState.client.is_(None)))
    except Exception:
        _LOG.warning("services.settings.read_language_setting: could not read the setting",
                     exc_info=True)
        return SYSTEM_LANGUAGE
    value = (row.value or "").strip() if row is not None else ""
    return value if value and valid_setting(value) else SYSTEM_LANGUAGE


async def read_reply_language(database: Any, locales: Any = None) -> str | None:
    """The BCP 47 tag of the engine-wide language, or None for English.

    The pack the ``language`` setting selects gives the tag (``system`` follows the engine
    host). Never raises: reading a setting must not be what stops a turn.
    """
    if locales is None:
        return None
    try:
        pack = locales.resolve(await read_language_setting(database))
    except Exception:
        _LOG.warning("services.settings.read_reply_language: could not resolve the language",
                     exc_info=True)
        return None
    return pack.locale if pack is not None else None


async def read_tool_retry_limit(database: Any) -> int:
    """The user's tool retry limit (engine-wide ``tool_retry_limit``, no tag or client).

    Missing, unreadable or out of range values give the default. Never raises: reading a
    setting must not be what stops a turn.
    """
    from subconscious_engine.agents import DEFAULT_TOOL_RETRIES, TOOL_RETRY_SETTING, parse_tool_retry_limit

    try:
        async with database.session() as session:
            row = await session.scalar(select(AppState).where(
                AppState.key == TOOL_RETRY_SETTING, AppState.tag.is_(None), AppState.client.is_(None)))
    except Exception:
        _LOG.warning("services.settings.read_tool_retry_limit: could not read the setting; "
                     "using the default", exc_info=True)
        return DEFAULT_TOOL_RETRIES
    return parse_tool_retry_limit(row.value) if row is not None else DEFAULT_TOOL_RETRIES
