"""Attachments that persist: limits, the blob store, the media routes and chat.send references."""

from __future__ import annotations

import asyncio
import hashlib
from pathlib import Path

import pytest
from sqlalchemy import select

from subconscious_engine.api.websocket import WebSocketSession, _parse_file_context
from subconscious_engine.agents import AgentExecutionResult
from subconscious_engine.media import (
    KIND_LIMITS,
    MAX_ATTACHMENTS,
    MediaStore,
    MediaTooLarge,
    kind_for,
    limit_for,
)
from subconscious_engine.storage.models import ConversationThread, Message, MessageMedia
from test_api import api_client, auth
from test_configured_tools import TurnSocket, turn_fixture


def run(coro):
    return asyncio.run(coro)


async def chunks(*parts: bytes):
    for part in parts:
        yield part


# --- limits ---------------------------------------------------------------------------------------


@pytest.mark.parametrize(
    ("media_type", "kind"),
    [
        ("image/png", "image"), ("audio/webm", "audio"), ("audio/webm;codecs=opus", "audio"),
        ("video/mp4", "video"), ("text/plain", "text"), ("application/json", "text"),
        ("application/pdf", "document"), ("application/octet-stream", "document"), ("", "document"),
        ("IMAGE/JPEG", "image"),
    ],
)
def test_kind_of_a_media_type(media_type, kind):
    assert kind_for(media_type) == kind


def test_limits_are_per_kind_and_video_is_the_largest():
    assert limit_for("audio/wav") == 25 * 1024 * 1024
    assert limit_for("video/mp4") == 100 * 1024 * 1024
    assert max(KIND_LIMITS.values()) == KIND_LIMITS["video"]
    assert MAX_ATTACHMENTS == 5


# --- the blob store --------------------------------------------------------------------------------


def test_the_same_bytes_are_stored_once(tmp_path):
    store = MediaStore(tmp_path / "media")
    first = store.put(b"hello")
    assert store.put(b"hello") == first == hashlib.sha256(b"hello").hexdigest()
    assert store.read(first) == b"hello"
    assert len([p for p in (tmp_path / "media").rglob("*") if p.is_file()]) == 1


def test_a_streamed_upload_is_hashed_and_leaves_no_scratch_file(tmp_path):
    store = MediaStore(tmp_path / "media")
    sha, size = run(store.put_stream(chunks(b"ab", b"cd", b"ef"), limit=100))
    assert (sha, size) == (hashlib.sha256(b"abcdef").hexdigest(), 6)
    assert store.read(sha) == b"abcdef"
    assert list((tmp_path / "media" / ".tmp").iterdir()) == []


def test_a_streamed_upload_stops_at_the_limit_and_keeps_nothing(tmp_path):
    store = MediaStore(tmp_path / "media")
    with pytest.raises(MediaTooLarge):
        run(store.put_stream(chunks(b"a" * 6, b"b" * 6), limit=10))
    assert [p for p in (tmp_path / "media").rglob("*") if p.is_file()] == []


@pytest.mark.parametrize("bad", ["", "../x", "A" * 64, "g" * 64, "a" * 63])
def test_the_store_refuses_names_that_are_not_a_sha256(tmp_path, bad):
    with pytest.raises(ValueError):
        MediaStore(tmp_path).path_for(bad)


# --- the routes -----------------------------------------------------------------------------------


def upload(client, body: bytes, *, name="note.wav", media_type="audio/wav", extra=""):
    return client.post(f"/api/v1/media?name={name}{extra}", content=body,
                       headers={**auth(), "Content-Type": media_type})


def test_upload_then_download_returns_the_same_bytes(tmp_path):
    async def scenario():
        async with api_client(tmp_path) as (client, app):
            created = await upload(client, b"RIFFdata", extra="&durationMs=1500")
            assert created.status_code == 201
            body = created.json()
            assert body["mediaType"] == "audio/wav" and body["kind"] == "audio" and body["size"] == 8
            assert body["durationMs"] == 1500 and body["name"] == "note.wav"
            assert body["sha256"] == hashlib.sha256(b"RIFFdata").hexdigest()
            fetched = await client.get(f"/api/v1/media/{body['id']}", headers=auth())
            assert fetched.status_code == 200 and fetched.content == b"RIFFdata"
            assert fetched.headers["content-type"].startswith("audio/wav")
            assert fetched.headers["x-content-type-options"] == "nosniff"
            assert fetched.headers["content-disposition"].startswith("inline")

    run(scenario())


def test_documents_and_scriptable_types_download_instead_of_opening(tmp_path):
    async def scenario():
        async with api_client(tmp_path) as (client, app):
            for media_type in ("text/html", "image/svg+xml", "application/pdf"):
                created = (await upload(client, b"<svg/>", name="x", media_type=media_type)).json()
                fetched = await client.get(f"/api/v1/media/{created['id']}", headers=auth())
                assert fetched.headers["content-disposition"].startswith("attachment"), media_type
                assert fetched.headers["content-security-policy"] == "sandbox"

    run(scenario())


@pytest.mark.parametrize("name", ["", "a/b", "a\\b", "x" * 256])
def test_upload_needs_a_plain_file_name(tmp_path, name):
    async def scenario():
        async with api_client(tmp_path) as (client, app):
            assert (await upload(client, b"x", name=name)).status_code == 400

    run(scenario())


def test_upload_rejects_empty_bodies_bad_types_and_bad_durations(tmp_path):
    async def scenario():
        async with api_client(tmp_path) as (client, app):
            assert (await upload(client, b"")).status_code == 400
            assert (await upload(client, b"x", media_type="not a type")).status_code == 400
            assert (await upload(client, b"x", extra="&durationMs=abc")).status_code == 400
            assert (await upload(client, b"x", extra="&durationMs=-1")).status_code == 400

    run(scenario())


def test_an_upload_over_its_kind_limit_is_refused_while_streaming(tmp_path, monkeypatch):
    from subconscious_engine.media import limits

    monkeypatch.setitem(limits.KIND_LIMITS, "audio", 10)

    async def scenario():
        async with api_client(tmp_path) as (client, app):
            refused = await upload(client, b"x" * 11)
            assert refused.status_code == 413
            assert (await upload(client, b"x" * 10)).status_code == 201
            media = Path(app.state.media_store.root)
            assert [p for p in (media / ".tmp").iterdir()] == []

    run(scenario())


def test_limits_route_serves_the_numbers_clients_use(tmp_path):
    async def scenario():
        async with api_client(tmp_path) as (client, app):
            body = (await client.get("/api/v1/media/limits", headers=auth())).json()
            assert body["maxAttachments"] == 5
            assert body["kinds"]["audio"] == 25 * 1024 * 1024
            assert body["kinds"]["video"] == 100 * 1024 * 1024

    run(scenario())


def test_removing_an_unsent_upload_deletes_the_file_unless_another_row_shares_it(tmp_path):
    async def scenario():
        async with api_client(tmp_path) as (client, app):
            first = (await upload(client, b"same")).json()
            second = (await upload(client, b"same", name="other.wav")).json()
            store = app.state.media_store
            assert (await client.delete(f"/api/v1/media/{first['id']}", headers=auth())).status_code == 204
            assert store.exists(first["sha256"])  # the second upload still uses the bytes
            assert (await client.delete(f"/api/v1/media/{second['id']}", headers=auth())).status_code == 204
            assert not store.exists(first["sha256"])
            assert (await client.delete(f"/api/v1/media/{second['id']}", headers=auth())).status_code == 404
            assert (await client.get(f"/api/v1/media/{second['id']}", headers=auth())).status_code == 404

    run(scenario())


def test_media_routes_need_the_engine_token(tmp_path):
    async def scenario():
        async with api_client(tmp_path) as (client, app):
            assert (await client.post("/api/v1/media?name=a", content=b"x")).status_code in {401, 403}
            assert (await client.get("/api/v1/media/limits")).status_code in {401, 403}

    run(scenario())


def test_hive_peers_and_thin_clients_cannot_reach_the_media_routes():
    from subconscious_engine.hive.authz import HIVE_PEER, THIN_CLIENT, authorize_http

    for role in (THIN_CLIENT, HIVE_PEER):
        assert authorize_http(role, "POST", "/api/v1/media") is False
        assert authorize_http(role, "GET", "/api/v1/media/abc") is False
        assert authorize_http(role, "DELETE", "/api/v1/media/abc") is False


# --- chat.send --------------------------------------------------------------------------------------


class PromptAgent:
    def __init__(self):
        self.prompt = None
        self.tools = []

    async def execute(self, config, prompt, history, tools, approve, system_prompt=None, event_sink=None):
        self.prompt, self.tools = prompt, list(tools)
        return AgentExecutionResult("ok", [])


def test_inline_attachments_still_parse_and_media_references_are_skipped():
    _, _, attachments = _parse_file_context({"attachments": [
        {"name": "a.txt", "media_type": "text/plain", "data": "aGk="},
        {"media_id": "abc"},
    ]})
    assert [(a.name, a.content) for a in attachments] == [("a.txt", b"hi")]


def test_more_than_five_entries_are_still_refused_before_any_work():
    with pytest.raises(ValueError):
        _parse_file_context({"attachments": [{"media_id": str(i)} for i in range(6)]})


async def send_with_media(tmp_path, entries, *, prepare=None):
    database, app, _ = await turn_fixture(tmp_path)
    agent = PromptAgent()
    app.state.agent_manager = agent
    session = WebSocketSession(TurnSocket(app))
    return database, app, agent, session


def test_a_turn_loads_an_upload_links_it_to_the_user_message_and_gives_the_tools_its_bytes(tmp_path):
    async def scenario():
        database, app, agent, session = await send_with_media(tmp_path, None)
        from subconscious_engine.media.routes import store_for

        sha = store_for(app).put(b"spoken words")
        async with database.session() as db:
            row = MessageMedia(kind="text", media_type="text/plain", name="note.txt", size=12, sha256=sha)
            db.add(row)
            await db.commit()
            uuid = row.uuid
        agent.tools = []
        outcome = await session._run_turn("t1", {
            "content": "what is this", "workspace_uuid": "ws",
            "file_context": {"attachments": [{"media_id": uuid}]},
        })
        assert outcome == ("done", None), session.socket.sent
        reader = next(t for t in agent.tools if t.name == "read_attachment")
        assert "spoken words" in str(reader.function(attachment_id="attachment-1"))
        async with database.session() as db:
            media = await db.scalar(select(MessageMedia).where(MessageMedia.uuid == uuid))
            message = await db.scalar(select(Message).where(Message.id == media.message_id))
            assert message.role == "user" and message.content == "what is this"

    run(scenario())

def test_a_turn_with_an_unknown_upload_fails_with_a_message_and_stores_nothing(tmp_path):
    async def scenario():
        database, app, agent, session = await send_with_media(tmp_path, None)
        outcome = await session._run_turn("t1", {
            "content": "hi", "workspace_uuid": "ws",
            "file_context": {"attachments": [{"media_id": "nope"}]},
        })
        assert outcome[0] == "failed" and "Attach it again" in outcome[1]
        assert agent.prompt is None
        async with database.session() as db:
            assert (await db.scalars(select(Message))).all() == []

    run(scenario())


def test_an_upload_cannot_be_sent_twice(tmp_path):
    async def scenario():
        database, app, agent, session = await send_with_media(tmp_path, None)
        from subconscious_engine.media.routes import store_for

        sha = store_for(app).put(b"once")
        async with database.session() as db:
            row = MessageMedia(kind="text", media_type="text/plain", name="a.txt", size=4, sha256=sha)
            db.add(row)
            await db.commit()
            uuid = row.uuid
        frame = {"content": "hi", "workspace_uuid": "ws", "file_context": {"attachments": [{"media_id": uuid}]}}
        assert (await session._run_turn("t1", frame))[0] == "done"
        second = await session._run_turn("t2", frame)
        assert second[0] == "failed" and "already sent" in second[1]

    run(scenario())


def test_inline_and_uploaded_attachments_share_the_five_file_cap(tmp_path):
    async def scenario():
        database, app, agent, session = await send_with_media(tmp_path, None)
        inline = [{"name": f"{i}.txt", "media_type": "text/plain", "data": "aGk="} for i in range(5)]
        outcome = await session._run_turn("t1", {
            "content": "hi", "workspace_uuid": "ws",
            "file_context": {"attachments": [*inline[:4], {"media_id": "a"}, {"media_id": "b"}]},
        })
        assert outcome[0] == "failed" and "at most 5" in outcome[1]

    run(scenario())


# --- messages carry their attachments ----------------------------------------------------------------


def test_the_message_list_includes_attachments_in_order(tmp_path):
    async def scenario():
        database, app, agent, session = await send_with_media(tmp_path, None)
        from subconscious_engine.media.routes import store_for

        store = store_for(app)
        async with database.session() as db:
            rows = [
                MessageMedia(kind="audio", media_type="audio/wav", name="b.wav", size=3,
                             sha256=store.put(b"bbb"), duration_ms=10, transcript="hello"),
                MessageMedia(kind="image", media_type="image/png", name="a.png", size=3,
                             sha256=store.put(b"aaa")),
            ]
            db.add_all(rows)
            await db.commit()
            ids = [r.uuid for r in rows]
        await session._run_turn("t1", {
            "content": "look", "workspace_uuid": "ws",
            "file_context": {"attachments": [{"media_id": i} for i in ids]},
        })
        async with database.session() as db:
            thread = await db.scalar(select(ConversationThread))
            thread_uuid = thread.uuid
        from subconscious_engine.services import MessageService

        async with database.session() as db:
            listed = await MessageService(db).list(thread_uuid)
        user = next(m for m in listed if m.role == "user")
        assert [a.name for a in user.attachments] == ["b.wav", "a.png"]
        assert user.attachments[0].transcript == "hello" and user.attachments[0].duration_ms == 10
        assistant = [m for m in listed if m.role != "user"]
        assert all(m.attachments == [] for m in assistant)
        dumped = user.model_dump(by_alias=True)
        assert dumped["attachments"][0]["mediaType"] == "audio/wav"

    run(scenario())


# --- negotiation: native, transcribed or not readable ----------------------------------------------


from types import SimpleNamespace  # noqa: E402

from subconscious_engine.audio.services import AudioServiceError, AudioServices  # noqa: E402
from subconscious_engine.capabilities import ModelCapabilities  # noqa: E402
from subconscious_engine.configuration.models import ModelConfig, ModelConfigurationDto  # noqa: E402
from subconscious_engine.media.adapt import plan_attachments  # noqa: E402
from subconscious_engine.tools import ContextAttachment  # noqa: E402

NATIVE = {"image/png", "audio/wav", "application/pdf", "text/plain", "video/mp4"}


def adapt_app(*, models: dict[str, ModelCapabilities]):
    """An app whose models are named by id; the resolver returns each model's flags."""
    configs = {name: ModelConfig(id=name, provider="Custom", model=name, api_key="k") for name in models}

    async def resolve_caps(provider, model, override=None):
        return models[model]

    async def list_models():
        return [ModelConfigurationDto(id=name, provider="Custom", model=name, hasApiKey=True) for name in configs]

    async def resolve(identifier):
        return configs.get(identifier)

    return SimpleNamespace(state=SimpleNamespace(
        capability_resolver=SimpleNamespace(resolve=resolve_caps),
        model_configuration_store=SimpleNamespace(list=list_models, resolve=resolve),
    ))


def attach(name, media_type, content=b"x", index=1):
    return ContextAttachment(f"attachment-{index}", name, media_type, content)


def test_a_model_that_reads_everything_gets_every_supported_file_as_a_part():
    app = adapt_app(models={"chat": ModelCapabilities(vision=True, audio_input=True, video_input=True, file_input=True)})
    items = [attach("a.png", "image/png"), attach("n.wav", "audio/wav"), attach("v.mp4", "video/mp4"),
             attach("d.pdf", "application/pdf"), attach("t.txt", "text/plain")]
    plan = plan_for(app, "chat", items)
    assert [i.name for i in plan.native] == ["a.png", "n.wav", "v.mp4", "d.pdf", "t.txt"]
    assert plan.notes == [] and plan.transcripts == {}


def plan_for(app, model, items):
    config = run(app.state.model_configuration_store.resolve(model))
    return run(plan_attachments(app, config, items, NATIVE))


def test_an_explicit_no_removes_the_file_and_tells_the_model():
    app = adapt_app(models={"chat": ModelCapabilities(vision=False, file_input=False)})
    plan = plan_for(app, "chat", [attach("a.png", "image/png"), attach("d.pdf", "application/pdf", index=2),
                                  attach("t.txt", "text/plain", index=3)])
    assert [i.name for i in plan.native] == ["t.txt"]
    assert "cannot see" in plan.notes[0] and "a.png" in plan.notes[0]
    assert "cannot read directly" in plan.notes[1]


def test_unknown_capabilities_keep_the_earlier_behaviour_of_sending_the_file():
    app = adapt_app(models={"chat": ModelCapabilities()})
    plan = plan_for(app, "chat", [attach("a.png", "image/png"), attach("n.wav", "audio/wav", index=2)])
    assert [i.name for i in plan.native] == ["a.png", "n.wav"] and plan.notes == []


def test_video_needs_an_explicit_yes():
    for flags in (ModelCapabilities(), ModelCapabilities(video_input=False)):
        app = adapt_app(models={"chat": flags})
        plan = plan_for(app, "chat", [attach("v.mp4", "video/mp4")])
        assert plan.native == [] and "cannot watch" in plan.notes[0]


def test_audio_a_model_cannot_hear_is_transcribed_by_a_speech_model(monkeypatch):
    seen = {}

    async def fake(self, config, audio, media_type="audio/webm", filename=None, language=None):
        seen.update(model=config.model, audio=audio, media_type=media_type, filename=filename)
        return "hello there"

    monkeypatch.setattr(AudioServices, "transcribe", fake)
    app = adapt_app(models={
        "chat": ModelCapabilities(audio_input=False),
        "whisper": ModelCapabilities(speech_to_text=True),
    })
    plan = plan_for(app, "chat", [attach("n.wav", "audio/wav", b"PCM")])
    assert plan.native == [] and plan.transcripts == {"attachment-1": "hello there"}
    assert seen == {"model": "whisper", "audio": b"PCM", "media_type": "audio/wav", "filename": "n.wav"}
    assert "hello there" in plan.notes[0] and "cannot listen" in plan.notes[0]


def test_audio_in_a_container_models_do_not_take_is_transcribed_even_if_the_model_hears(monkeypatch):
    async def fake(self, config, audio, media_type="audio/webm", filename=None, language=None):
        return "from webm"

    monkeypatch.setattr(AudioServices, "transcribe", fake)
    app = adapt_app(models={"chat": ModelCapabilities(audio_input=True), "whisper": ModelCapabilities(speech_to_text=True)})
    plan = plan_for(app, "chat", [attach("n.webm", "audio/webm")])
    assert plan.native == [] and plan.transcripts == {"attachment-1": "from webm"}


def test_audio_with_no_speech_model_is_reported_not_dropped_silently():
    app = adapt_app(models={"chat": ModelCapabilities(audio_input=False)})
    plan = plan_for(app, "chat", [attach("n.wav", "audio/wav")])
    assert plan.native == [] and "no speech-to-text model" in plan.notes[0]


def test_a_failed_transcription_is_reported_and_does_not_stop_the_other_files(monkeypatch):
    async def fake(self, config, audio, media_type="audio/webm", filename=None, language=None):
        raise AudioServiceError("provider down", 502)

    monkeypatch.setattr(AudioServices, "transcribe", fake)
    app = adapt_app(models={"chat": ModelCapabilities(audio_input=False), "whisper": ModelCapabilities(speech_to_text=True)})
    plan = plan_for(app, "chat", [attach("n.wav", "audio/wav"), attach("t.txt", "text/plain", index=2)])
    assert [i.name for i in plan.native] == ["t.txt"]
    assert "could not be transcribed (provider down)" in plan.notes[0]


def test_a_long_transcript_is_cut_in_the_prompt_but_kept_whole_for_storage(monkeypatch):
    async def fake(self, config, audio, media_type="audio/webm", filename=None, language=None):
        return "w" * 50_000

    monkeypatch.setattr(AudioServices, "transcribe", fake)
    app = adapt_app(models={"chat": ModelCapabilities(audio_input=False), "whisper": ModelCapabilities(speech_to_text=True)})
    plan = plan_for(app, "chat", [attach("n.wav", "audio/wav")])
    assert len(plan.transcripts["attachment-1"]) == 50_000 and len(plan.notes[0]) < 21_000