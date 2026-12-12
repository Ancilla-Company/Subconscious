"""On-device speech-to-text: catalogue, download, selection, the virtual model and inference."""

import asyncio
import hashlib
import io
import tarfile
import wave
from types import SimpleNamespace

import httpx
import pytest
from httpx import ASGITransport, AsyncClient

from subconscious_engine.api.app import create_app
from subconscious_engine.audio import LOCAL_MODEL_ID, AudioServices, LocalSpeech
from subconscious_engine.audio.local_speech import (
    LOCAL_SPEECH_MODELS,
    LocalSpeechSpec,
    decode_wav,
)
from subconscious_engine.auth import EngineAuthToken
from subconscious_engine.storage import Database
from test_hive_tasks import run


def make_archive(files: dict[str, bytes], extra: dict[str, bytes] | None = None) -> bytes:
    """A .tar.bz2 shaped like the real ones: one top folder, wanted files, and others."""
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w:bz2") as bundle:
        for name, data in {**files, **(extra or {})}.items():
            info = tarfile.TarInfo(f"model-dir/{name}")
            info.size = len(data)
            bundle.addfile(info, io.BytesIO(data))
        # A path-traversal member must never be written outside the model folder.
        evil = tarfile.TarInfo("../escape.txt")
        evil.size = 4
        bundle.addfile(evil, io.BytesIO(b"evil"))
    return buffer.getvalue()


def spec_for(archive: bytes, **overrides) -> LocalSpeechSpec:
    values = dict(
        id="tiny-test", name="Tiny test", description="d", kind="fake",
        archive="https://models.example/tiny.tar.bz2",
        sha256=hashlib.sha256(archive).hexdigest(), archive_bytes=len(archive),
        roles=(("model", "a.bin"), ("tokens", "tokens.txt")), max_seconds=1.0,
    )
    values.update(overrides)
    return LocalSpeechSpec(**values)


def wav_bytes(seconds: float = 0.5, rate: int = 16000, channels: int = 1, width: int = 2) -> bytes:
    out = io.BytesIO()
    with wave.open(out, "wb") as writer:
        writer.setnchannels(channels)
        writer.setsampwidth(width)
        writer.setframerate(rate)
        writer.writeframes(b"\x10\x00" * int(seconds * rate) * channels if width == 2
                           else b"\x10" * int(seconds * rate) * channels * width)
    return out.getvalue()


class FakeRecognizer:
    """Stands in for sherpa-onnx: records what it was given and answers per call."""

    def __init__(self):
        self.pieces = []

    def create_stream(self):
        recognizer = self
        stream = SimpleNamespace(result=SimpleNamespace(text=""))

        def accept(rate, samples):
            recognizer.pieces.append((rate, len(samples)))
            stream.result.text = f" piece {len(recognizer.pieces)} "

        stream.accept_waveform = accept
        return stream

    def decode_stream(self, stream):
        pass


def speech_for(tmp_path, archive: bytes, spec: LocalSpeechSpec, status: int = 200):
    recognizer = FakeRecognizer()
    built = []

    def handler(request: httpx.Request) -> httpx.Response:
        assert str(request.url) == spec.archive
        return httpx.Response(status, content=archive,
                              headers={"content-length": str(len(archive))})

    speech = LocalSpeech(
        tmp_path / "speech",
        http_client=lambda: httpx.AsyncClient(transport=httpx.MockTransport(handler)),
        recognizer_factory=lambda s, directory: built.append((s.id, directory)) or recognizer,
        models=(spec,),
    )
    return speech, recognizer, built


async def settled(speech: LocalSpeech, model_id: str, timeout: float = 30.0) -> dict:
    """Waits for the background download; generous because a cold first run is slow."""
    deadline = asyncio.get_running_loop().time() + timeout
    while True:
        entry = next(m for m in speech.snapshot()["models"] if m["id"] == model_id)
        if entry["state"] in ("ready", "error"):
            return entry
        if asyncio.get_running_loop().time() > deadline:
            raise AssertionError(f"download did not finish: {entry}")
        await asyncio.sleep(0.02)


def client_for(app):
    return AsyncClient(transport=ASGITransport(app=app), base_url="http://t",
                       headers={"Authorization": "Bearer tok"})


# --- catalogue --------------------------------------------------------------------------------


def test_catalogue_offers_three_small_english_models_with_pinned_checksums():
    assert [m.id for m in LOCAL_SPEECH_MODELS] == [
        "moonshine-tiny-en", "parakeet-110m-en", "whisper-tiny-en"]
    for model in LOCAL_SPEECH_MODELS:
        assert model.languages == ("en",)
        assert model.archive.startswith("https://github.com/k2-fsa/sherpa-onnx/releases/")
        assert len(model.sha256) == 64 and model.sha256 == model.sha256.lower()
        assert model.archive_bytes < 150 * 1024 * 1024


def test_nothing_is_selected_or_downloaded_by_default(tmp_path):
    speech = LocalSpeech(tmp_path / "speech", recognizer_factory=lambda s, d: None)
    snapshot = speech.snapshot()
    assert snapshot["selectedId"] is None
    assert {m["state"] for m in snapshot["models"]} == {"notInstalled"}
    assert speech.virtual_config() is None and speech.model_dto() is None
    assert not (tmp_path / "speech").exists()


# --- download ---------------------------------------------------------------------------------


def test_downloading_a_model_verifies_and_unpacks_only_the_named_files(tmp_path):
    files = {"a.bin": b"weights", "tokens.txt": b"tokens"}
    archive = make_archive(files, extra={"float32.onnx": b"x" * 500, "test_wavs/0.wav": b"w"})
    spec = spec_for(archive)

    async def scenario():
        speech, _, _ = speech_for(tmp_path, archive, spec)
        speech.select("tiny-test"); speech.download("tiny-test")
        assert speech.selected_id == "tiny-test"
        entry = await settled(speech, "tiny-test")
        assert entry["state"] == "ready" and entry["progress"] == 1.0 and entry["error"] is None
        folder = tmp_path / "speech" / "tiny-test"
        assert sorted(p.name for p in folder.iterdir()) == [".ready", "a.bin", "tokens.txt"]
        assert (folder / "a.bin").read_bytes() == b"weights"
        assert not (tmp_path / "escape.txt").exists()
        assert not (tmp_path / "speech" / "escape.txt").exists()
        assert not list((tmp_path / "speech").glob("*.part"))
        # A new process sees the same state: it is on disk, not in memory.
        again = LocalSpeech(tmp_path / "speech", models=(spec,),
                            recognizer_factory=lambda s, d: None)
        assert again.snapshot()["selectedId"] == "tiny-test"
        assert again.ready_spec() is not None

    run(scenario())


def test_a_checksum_mismatch_is_discarded_and_reported(tmp_path):
    archive = make_archive({"a.bin": b"w", "tokens.txt": b"t"})
    spec = spec_for(archive, sha256="0" * 64)

    async def scenario():
        speech, _, _ = speech_for(tmp_path, archive, spec)
        speech.select("tiny-test"); speech.download("tiny-test")
        entry = await settled(speech, "tiny-test")
        assert entry["state"] == "error" and "checksum" in entry["error"]
        assert not (tmp_path / "speech" / "tiny-test").exists()
        assert speech.ready_spec() is None

    run(scenario())


def test_server_errors_and_incomplete_archives_are_reported_and_can_be_retried(tmp_path):
    archive = make_archive({"a.bin": b"w"})  # tokens.txt is missing
    spec = spec_for(archive)

    async def scenario():
        failing, _, _ = speech_for(tmp_path, archive, spec, status=503)
        failing.select("tiny-test"); failing.download("tiny-test")
        assert "503" in (await settled(failing, "tiny-test"))["error"]
        incomplete, _, _ = speech_for(tmp_path, archive, spec)
        incomplete.select("tiny-test"); incomplete.download("tiny-test")
        assert "tokens.txt" in (await settled(incomplete, "tiny-test"))["error"]
        assert not (tmp_path / "speech" / "tiny-test").exists()
        # Choosing it again after the problem starts a fresh attempt.
        incomplete.select("tiny-test"); incomplete.download("tiny-test")
        assert incomplete.snapshot()["models"][0]["state"] in ("downloading", "error")

    run(scenario())


def test_unknown_models_are_refused_and_choosing_none_clears_the_selection(tmp_path):
    archive = make_archive({"a.bin": b"w", "tokens.txt": b"t"})
    spec = spec_for(archive)

    async def scenario():
        speech, _, _ = speech_for(tmp_path, archive, spec)
        with pytest.raises(Exception) as caught:
            speech.select("nope")
        assert getattr(caught.value, "status_code", None) == 404
        speech.select("tiny-test"); speech.download("tiny-test")
        await settled(speech, "tiny-test")
        speech.select(None)
        assert speech.selected_id is None and speech.model_dto() is None

    run(scenario())


def test_removing_a_model_deletes_its_files_but_keeps_it_chosen(tmp_path):
    archive = make_archive({"a.bin": b"w", "tokens.txt": b"t"})
    spec = spec_for(archive)

    async def scenario():
        speech, _, _ = speech_for(tmp_path, archive, spec)
        speech.select("tiny-test"); speech.download("tiny-test")
        await settled(speech, "tiny-test")
        await speech.remove("tiny-test")
        assert not (tmp_path / "speech" / "tiny-test").exists()
        assert speech.selected_id == "tiny-test" and speech.model_dto() is None
        assert speech.snapshot()["models"][0]["state"] == "notInstalled"
        speech.download("tiny-test")  # it can be fetched again
        assert (await settled(speech, "tiny-test"))["state"] == "ready"

    run(scenario())


# --- inference --------------------------------------------------------------------------------


def test_decode_wav_mixes_channels_and_refuses_other_formats():
    samples, rate = decode_wav(wav_bytes(0.25, rate=16000, channels=2))
    assert rate == 16000 and len(samples) == 4000 and samples.dtype.name == "float32"
    for bad in (b"not audio at all", wav_bytes(width=1)):
        with pytest.raises(Exception) as caught:
            decode_wav(bad)
        assert caught.value.status_code == 415


def test_long_recordings_are_transcribed_in_pieces_and_the_recogniser_is_reused(tmp_path):
    archive = make_archive({"a.bin": b"w", "tokens.txt": b"t"})
    spec = spec_for(archive, max_seconds=1.0)

    async def scenario():
        speech, recognizer, built = speech_for(tmp_path, archive, spec)
        speech.select("tiny-test"); speech.download("tiny-test")
        await settled(speech, "tiny-test")
        text = await speech.transcribe("tiny-test", wav_bytes(2.5))
        assert text == "piece 1 piece 2 piece 3"
        assert [pieces for _, pieces in recognizer.pieces] == [16000, 16000, 8000]
        await speech.transcribe("tiny-test", wav_bytes(0.5))
        assert len(built) == 1
        assert await speech.transcribe("tiny-test", wav_bytes(0)) == ""

    run(scenario())


def test_transcribing_before_the_download_finishes_says_so(tmp_path):
    archive = make_archive({"a.bin": b"w", "tokens.txt": b"t"})
    spec = spec_for(archive)

    async def scenario():
        speech, _, _ = speech_for(tmp_path, archive, spec)
        with pytest.raises(Exception) as caught:
            await speech.transcribe("tiny-test", wav_bytes())
        assert caught.value.status_code == 409

    run(scenario())


# --- REST -------------------------------------------------------------------------------------


def build_app(tmp_path, speech: LocalSpeech):
    store = SimpleNamespace(
        resolve=lambda identifier: _none(), list=lambda: _empty())
    return create_app(Database(tmp_path / "t.db"), EngineAuthToken("tok"),
                      model_configuration_store=store, local_speech=speech)


async def _none():
    return None


async def _empty():
    return []


def test_rest_flow_choose_download_then_dictate_through_the_ordinary_route(tmp_path):
    archive = make_archive({"a.bin": b"w", "tokens.txt": b"t"})
    spec = spec_for(archive, max_seconds=30.0)

    async def scenario():
        speech, _, _ = speech_for(tmp_path, archive, spec)
        app = build_app(tmp_path, speech)
        assert app.state.audio_services.local is speech
        async with client_for(app) as http:
            state = (await http.get("/api/v1/audio/local")).json()
            assert state["selectedId"] is None and state["models"][0]["state"] == "notInstalled"
            assert LOCAL_MODEL_ID not in [m["id"] for m in (await http.get("/api/v1/models")).json()]
            # Nothing usable yet: the route says what to do instead of failing obscurely.
            early = await http.post(f"/api/v1/audio/transcriptions?modelId={LOCAL_MODEL_ID}",
                                    content=wav_bytes(), headers={"Content-Type": "audio/wav"})
            assert early.status_code == 409 and "Settings" in early.json()["error"]

            chosen = await http.put("/api/v1/audio/local", json={"selectedId": "tiny-test"})
            assert chosen.status_code == 200 and chosen.json()["selectedId"] == "tiny-test"
            # Choosing is not downloading: nothing is fetched until it is asked for.
            assert chosen.json()["models"][0]["state"] == "notInstalled"
            assert (await http.get("/api/v1/audio/local")).json()["models"][0]["state"] == "notInstalled"
            assert LOCAL_MODEL_ID not in [m["id"] for m in (await http.get("/api/v1/models")).json()]
            started = await http.post("/api/v1/audio/local/tiny-test/download")
            assert started.status_code == 200 and started.json()["models"][0]["state"] == "downloading"
            await settled(speech, "tiny-test")
            # Asking again once it is here changes nothing.
            again = await http.post("/api/v1/audio/local/tiny-test/download")
            assert again.status_code == 200 and again.json()["models"][0]["state"] == "ready"
            assert (await http.post("/api/v1/audio/local/nope/download")).status_code == 404

            models = {m["id"]: m for m in (await http.get("/api/v1/models")).json()}
            local = models[LOCAL_MODEL_ID]
            assert local["capabilities"]["speechToText"] is True
            assert local["capabilities"]["chat"] is False
            assert "on this device" in local["name"]

            heard = await http.post(f"/api/v1/audio/transcriptions?modelId={LOCAL_MODEL_ID}",
                                    content=wav_bytes(), headers={"Content-Type": "audio/wav"})
            assert heard.status_code == 200 and heard.json() == {"text": "piece 1"}
            webm = await http.post(f"/api/v1/audio/transcriptions?modelId={LOCAL_MODEL_ID}",
                                   content=b"\x1aE\xdf\xa3 webm", headers={"Content-Type": "audio/webm"})
            assert webm.status_code == 415
            # Speech output is not something the local model does.
            assert (await http.post("/api/v1/audio/speech",
                                    json={"modelId": LOCAL_MODEL_ID, "input": "hi"})).status_code == 409

            assert (await http.put("/api/v1/audio/local", json={"selectedId": "nope"})).status_code == 404
            assert (await http.put("/api/v1/audio/local", json={"selectedId": 7})).status_code == 400
            gone = await http.delete("/api/v1/audio/local/tiny-test")
            assert gone.status_code == 200 and gone.json()["models"][0]["state"] == "notInstalled"
            assert LOCAL_MODEL_ID not in [m["id"] for m in (await http.get("/api/v1/models")).json()]
            assert (await http.delete("/api/v1/audio/local/nope")).status_code == 404

    run(scenario())


def test_audio_attachments_fall_back_to_the_local_model(tmp_path):
    from subconscious_engine.media.adapt import transcription_model

    archive = make_archive({"a.bin": b"w", "tokens.txt": b"t"})
    spec = spec_for(archive, max_seconds=30.0)

    async def scenario():
        speech, _, _ = speech_for(tmp_path, archive, spec)
        app = build_app(tmp_path, speech)
        assert await transcription_model(app) is None
        speech.select("tiny-test"); speech.download("tiny-test")
        await settled(speech, "tiny-test")
        config = await transcription_model(app)
        assert config is not None and config.id == LOCAL_MODEL_ID
        assert await app.state.audio_services.transcribe(config, wav_bytes(), "audio/wav") == "piece 1"

    run(scenario())


def test_a_remote_provider_is_unaffected_by_the_local_option():
    seen = []

    def provider(request: httpx.Request) -> httpx.Response:
        seen.append(request.url.path)
        return httpx.Response(200, json={"text": "cloud"})

    from subconscious_engine.configuration.models import ModelConfig

    async def scenario():
        audio = AudioServices(httpx.AsyncClient(transport=httpx.MockTransport(provider)))
        config = ModelConfig(id="x", provider="openai", model="whisper-1", api_key="k")
        assert await audio.transcribe(config, b"RIFF", "audio/wav") == "cloud"
        assert seen == ["/v1/audio/transcriptions"]

    run(scenario())


# --- selecting is not downloading ---------------------------------------------------------------


def test_choosing_a_model_does_not_download_it(tmp_path):
    archive = make_archive({"a.bin": b"w", "tokens.txt": b"t"})
    spec = spec_for(archive)

    async def scenario():
        speech, _, _ = speech_for(tmp_path, archive, spec)
        speech.select("tiny-test")
        await asyncio.sleep(0.2)
        entry = speech.snapshot()["models"][0]
        assert speech.selected_id == "tiny-test" and entry["state"] == "notInstalled"
        assert speech.model_dto() is None  # chosen but not here yet, so not offered for dictation
        assert not (tmp_path / "speech" / "tiny-test").exists()
        with pytest.raises(Exception) as caught:
            await speech.transcribe("tiny-test", wav_bytes())
        assert caught.value.status_code == 409

    run(scenario())


def test_download_is_a_no_op_for_a_model_that_is_already_here(tmp_path):
    archive = make_archive({"a.bin": b"w", "tokens.txt": b"t"})
    spec = spec_for(archive)
    requests = []

    async def scenario():
        speech, _, _ = speech_for(tmp_path, archive, spec)
        original = speech._http_client
        speech._http_client = lambda: requests.append(1) or original()
        speech.download("tiny-test")
        await settled(speech, "tiny-test")
        speech.download("tiny-test")
        await asyncio.sleep(0.1)
        assert len(requests) == 1 and speech.snapshot()["models"][0]["state"] == "ready"

    run(scenario())


# --- models the user adds to the folder ---------------------------------------------------------


def add_model(root, name: str, files: dict[str, bytes]):
    folder = root / "speech" / name
    folder.mkdir(parents=True)
    for file_name, data in files.items():
        (folder / file_name).write_bytes(data)
    return folder


def plain_speech(tmp_path) -> LocalSpeech:
    return LocalSpeech(tmp_path / "speech", recognizer_factory=lambda s, d: FakeRecognizer(),
                       models=())


def test_models_dropped_into_the_folder_are_found_by_their_files(tmp_path):
    add_model(tmp_path, "sherpa-onnx-whisper-base.en", {
        "base.en-encoder.int8.onnx": b"e8", "base.en-encoder.onnx": b"e32" * 10,
        "base.en-decoder.int8.onnx": b"d8", "base.en-decoder.onnx": b"d32" * 10,
        "base.en-tokens.txt": b"t", "README.md": b"x"})
    add_model(tmp_path, "sherpa-onnx-moonshine-base-en", {
        "encoder_model.ort": b"e", "decoder_model_merged.ort": b"d", "tokens.txt": b"t"})
    add_model(tmp_path, "sherpa-onnx-moonshine-v1", {
        "preprocess.onnx": b"p", "encode.int8.onnx": b"e", "uncached_decode.int8.onnx": b"u",
        "cached_decode.int8.onnx": b"c", "tokens.txt": b"t"})
    add_model(tmp_path, "icefall-zipformer", {
        "encoder-epoch-99.onnx": b"e", "decoder-epoch-99.onnx": b"d",
        "joiner-epoch-99.onnx": b"j", "tokens.txt": b"t"})
    add_model(tmp_path, "sherpa-onnx-nemo-parakeet-tdt-0.6b", {"model.int8.onnx": b"m", "tokens.txt": b"t"})
    add_model(tmp_path, "sherpa-onnx-sense-voice-zh-en", {"model.int8.onnx": b"m", "tokens.txt": b"t"})
    add_model(tmp_path, "sherpa-onnx-paraformer-en", {"model.onnx": b"m", "tokens.txt": b"t"})

    models = {m["id"]: m for m in plain_speech(tmp_path).snapshot()["models"]}
    assert set(models) == {f"custom:{n}" for n in (
        "sherpa-onnx-whisper-base.en", "sherpa-onnx-moonshine-base-en", "sherpa-onnx-moonshine-v1",
        "icefall-zipformer", "sherpa-onnx-nemo-parakeet-tdt-0.6b", "sherpa-onnx-sense-voice-zh-en",
        "sherpa-onnx-paraformer-en")}
    assert all(m["custom"] and m["state"] == "ready" and m["progress"] == 1.0 for m in models.values())

    speech = plain_speech(tmp_path)
    kinds = {s.folder: s.kind for s in speech._custom_models().values()}
    assert kinds == {
        "sherpa-onnx-whisper-base.en": "whisper", "sherpa-onnx-moonshine-base-en": "moonshine_v2",
        "sherpa-onnx-moonshine-v1": "moonshine", "icefall-zipformer": "transducer",
        "sherpa-onnx-nemo-parakeet-tdt-0.6b": "nemo_ctc", "sherpa-onnx-sense-voice-zh-en": "sense_voice",
        "sherpa-onnx-paraformer-en": "paraformer"}
    whisper = speech.spec("custom:sherpa-onnx-whisper-base.en")
    # The smaller int8 files are used, and only what the model needs counts towards its size.
    assert dict(whisper.roles) == {"encoder": "base.en-encoder.int8.onnx",
                                   "decoder": "base.en-decoder.int8.onnx",
                                   "tokens": "base.en-tokens.txt"}
    assert whisper.archive_bytes == 2 + 2 + 1 and whisper.language == "en"
    assert speech.spec("custom:sherpa-onnx-sense-voice-zh-en").language == ""


def test_a_new_folder_appears_without_restarting_and_unrecognised_ones_are_ignored(tmp_path):
    speech = plain_speech(tmp_path)
    assert speech.snapshot()["models"] == []
    (tmp_path / "speech" / "notes").mkdir(parents=True)
    (tmp_path / "speech" / "notes" / "readme.txt").write_text("hi")
    add_model(tmp_path, "just-weights", {"model.onnx": b"m"})  # no tokens.txt
    add_model(tmp_path, "mystery", {"model.onnx": b"m", "tokens.txt": b"t"})  # family unknown
    add_model(tmp_path, "half.part", {"a": b"x"})
    assert speech.snapshot()["models"] == []

    add_model(tmp_path, "my-parakeet", {"model.int8.onnx": b"m", "tokens.txt": b"t"})
    assert [m["id"] for m in speech.snapshot()["models"]] == ["custom:my-parakeet"]


def test_a_manifest_names_the_model_and_says_what_kind_it_is(tmp_path):
    import json as _json
    add_model(tmp_path, "mystery", {
        "model.onnx": b"m", "tokens.txt": b"t",
        "model.json": _json.dumps({"name": "Office mic model", "type": "nemo_ctc",
                                   "description": "Tuned for the office.", "language": "en"}).encode()})
    add_model(tmp_path, "broken-manifest", {
        "model.int8.onnx": b"m", "tokens.txt": b"t", "model.json": b"{not json"})
    models = {m["id"]: m for m in plain_speech(tmp_path).snapshot()["models"]}
    entry = models["custom:mystery"]
    assert entry["name"] == "Office mic model" and entry["description"] == "Tuned for the office."
    assert entry["languages"] == ["en"]
    # An unreadable manifest is ignored, and with nothing else saying what family the files
    # are, the folder is left out rather than guessed at.
    assert "custom:broken-manifest" not in models


def test_a_hand_added_model_can_be_chosen_and_used_with_no_download(tmp_path):
    add_model(tmp_path, "my-parakeet", {"model.int8.onnx": b"m", "tokens.txt": b"t"})
    built = []

    async def scenario():
        speech = LocalSpeech(tmp_path / "speech", models=(),
                             recognizer_factory=lambda s, d: built.append((s.kind, d.name)) or FakeRecognizer())
        speech.select("custom:my-parakeet")
        assert speech.selected_id == "custom:my-parakeet"
        assert speech.model_dto() is not None and speech.virtual_config().model == "custom:my-parakeet"
        assert await speech.transcribe("custom:my-parakeet", wav_bytes()) == "piece 1"
        assert built == [("nemo_ctc", "my-parakeet")]
        speech.download("custom:my-parakeet")  # nothing to fetch
        assert speech.snapshot()["models"][0]["state"] == "ready"
        # Its files are the user's: the engine refuses to delete them.
        with pytest.raises(Exception) as caught:
            await speech.remove("custom:my-parakeet")
        assert caught.value.status_code == 409 and (tmp_path / "speech" / "my-parakeet").exists()

    run(scenario())


def test_a_choice_is_forgotten_when_its_folder_is_deleted(tmp_path):
    folder = add_model(tmp_path, "my-parakeet", {"model.int8.onnx": b"m", "tokens.txt": b"t"})
    speech = plain_speech(tmp_path)
    speech.select("custom:my-parakeet")
    assert speech.snapshot()["selectedId"] == "custom:my-parakeet"
    shutil_rmtree(folder)
    assert speech.snapshot()["selectedId"] is None and speech.model_dto() is None


def shutil_rmtree(path):
    import shutil
    shutil.rmtree(path)


def test_the_snapshot_says_where_to_put_models_and_catalogue_folders_are_not_listed_twice(tmp_path):
    archive = make_archive({"a.bin": b"w", "tokens.txt": b"t"})
    spec = spec_for(archive)

    async def scenario():
        speech, _, _ = speech_for(tmp_path, archive, spec)
        speech.download("tiny-test")
        await settled(speech, "tiny-test")
        snapshot = speech.snapshot()
        assert snapshot["directory"] == str(tmp_path / "speech")
        # The downloaded catalogue model sits in a folder too, but is listed once, not as custom.
        assert [(m["id"], m["custom"]) for m in snapshot["models"]] == [("tiny-test", False)]

    run(scenario())
