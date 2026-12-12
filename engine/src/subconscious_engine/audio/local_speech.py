"""Speech-to-text that runs inside the engine, on this machine, with sherpa-onnx.

The user picks a model and presses Download for one of the small English models offered.
The engine downloads it once (checked against a pinned SHA-256), unpacks only the files it
needs, and keeps the recogniser loaded for the next recording. Nothing is downloaded until
the user asks, and recordings never leave the machine.

Models the user puts in the speech models folder themselves (for example an extracted
sherpa-onnx release) are found automatically each time the list is read, and need no download.

The chosen model is exposed to every client as one virtual model, ``LOCAL_MODEL_ID``, with
the ``speech_to_text`` capability. Clients therefore find it through ``GET /api/v1/models``
and use it through the ordinary ``/api/v1/audio/transcriptions`` route.
"""

from __future__ import annotations

import asyncio
import hashlib
import importlib.util
import io
import json
import logging
import re
import shutil
import tarfile
import threading
import wave
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import httpx

from subconscious_engine.capabilities import ModelCapabilities
from subconscious_engine.configuration.models import ModelConfig, ModelDto

_LOG = logging.getLogger(__name__)

LOCAL_PROVIDER = "local"
LOCAL_MODEL_ID = "local-speech-to-text"
CUSTOM_PREFIX = "custom:"

_RELEASE = "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models"
_READY_MARKER = ".ready"
_SELECTION_FILE = "selection.json"
_MANIFEST_FILE = "model.json"
_CHUNK_BYTES = 256 * 1024
_SAMPLE_RATE_LIMITS = (8_000, 192_000)
_MODEL_SUFFIXES = (".onnx", ".ort")


class LocalSpeechError(RuntimeError):
    """A local transcription or download problem; the message is user presentable."""

    def __init__(self, message: str, status_code: int = 500) -> None:
        super().__init__(message)
        self.status_code = status_code


@dataclass(frozen=True, slots=True)
class LocalSpeechSpec:
    id: str
    name: str
    description: str
    kind: str  # which sherpa-onnx constructor reads the files
    roles: tuple[tuple[str, str], ...]  # what each file is for: (role, file name)
    max_seconds: float  # longer recordings are transcribed in pieces of this length
    archive: str = ""
    sha256: str = ""
    archive_bytes: int = 0  # the download for a catalogue model; the files' size for a custom one
    languages: tuple[str, ...] = ("en",)
    language: str = "en"  # passed to Whisper; empty lets a multilingual model detect it
    folder: str = ""  # the model's folder when it is not named after its id
    custom: bool = False  # put in the folder by the user, not downloaded by the engine

    @property
    def files(self) -> tuple[str, ...]:
        return tuple(name for _, name in self.roles)

    def role(self, name: str) -> str:
        return dict(self.roles)[name]


# The three small English models offered. Sizes are the download; the unpacked files are what
# is kept (Whisper's archive also holds float32 copies that are not needed).
LOCAL_SPEECH_MODELS: tuple[LocalSpeechSpec, ...] = (
    LocalSpeechSpec(
        id="moonshine-tiny-en",
        name="Moonshine Tiny (English)",
        description="Smallest and fastest. Built for short dictation.",
        kind="moonshine_v2",
        roles=(("encoder", "encoder_model.ort"), ("decoder", "decoder_model_merged.ort"),
               ("tokens", "tokens.txt")),
        archive=f"{_RELEASE}/sherpa-onnx-moonshine-tiny-en-quantized-2026-02-27.tar.bz2",
        sha256="9ec31b342d8fa3240c3b81b8f82e1cf7e3ac467c93ca5a999b741d5887164f8d",
        archive_bytes=29_858_559,
        max_seconds=30.0,
    ),
    LocalSpeechSpec(
        id="parakeet-110m-en",
        name="Parakeet 110M (English)",
        description="NVIDIA's compact English model. Larger download, fast once loaded.",
        kind="nemo_ctc",
        roles=(("model", "model.int8.onnx"), ("tokens", "tokens.txt")),
        archive=f"{_RELEASE}/sherpa-onnx-nemo-parakeet_tdt_ctc_110m-en-36000-int8.tar.bz2",
        sha256="17f945007b52ccd8b7200ffc7c5652e9e8e961dfdf479cefcabd06cf5703630b",
        archive_bytes=104_337_827,
        max_seconds=600.0,
    ),
    LocalSpeechSpec(
        id="whisper-tiny-en",
        name="Whisper Tiny (English)",
        description="OpenAI Whisper, smallest English model. A familiar baseline.",
        kind="whisper",
        roles=(("encoder", "tiny.en-encoder.int8.onnx"), ("decoder", "tiny.en-decoder.int8.onnx"),
               ("tokens", "tiny.en-tokens.txt")),
        archive=f"{_RELEASE}/sherpa-onnx-whisper-tiny.en.tar.bz2",
        sha256="2bd6cf965c8bb3e068ef9fa2191387ee63a9dfa2a4e37582a8109641c20005dd",
        archive_bytes=118_071_777,
        max_seconds=28.0,
    ),
)


def sherpa_installed() -> bool:
    return importlib.util.find_spec("sherpa_onnx") is not None


def _build_recognizer(spec: LocalSpeechSpec, directory: Path) -> Any:
    """The real sherpa-onnx recogniser for ``spec``. Imported late: it is a large library."""
    try:
        import sherpa_onnx
    except ImportError as error:
        raise LocalSpeechError(
            "Local speech-to-text needs the sherpa-onnx package, which is not installed.", 501
        ) from error
    path = {role: str(directory / name) for role, name in spec.roles}
    recognizer = sherpa_onnx.OfflineRecognizer
    threads = 2
    try:
        if spec.kind == "moonshine_v2":
            return recognizer.from_moonshine_v2(
                encoder=path["encoder"], decoder=path["decoder"], tokens=path["tokens"],
                num_threads=threads)
        if spec.kind == "moonshine":
            return recognizer.from_moonshine(
                preprocessor=path["preprocessor"], encoder=path["encoder"],
                uncached_decoder=path["uncached_decoder"], cached_decoder=path["cached_decoder"],
                tokens=path["tokens"], num_threads=threads)
        if spec.kind == "nemo_ctc":
            return recognizer.from_nemo_ctc(
                model=path["model"], tokens=path["tokens"], num_threads=threads)
        if spec.kind == "whisper":
            return recognizer.from_whisper(
                encoder=path["encoder"], decoder=path["decoder"], tokens=path["tokens"],
                language=spec.language, task="transcribe", num_threads=threads)
        if spec.kind == "transducer":
            return recognizer.from_transducer(
                encoder=path["encoder"], decoder=path["decoder"], joiner=path["joiner"],
                tokens=path["tokens"], num_threads=threads)
        if spec.kind == "sense_voice":
            return recognizer.from_sense_voice(
                model=path["model"], tokens=path["tokens"], language=spec.language,
                use_itn=True, num_threads=threads)
        if spec.kind == "paraformer":
            return recognizer.from_paraformer(
                paraformer=path["model"], tokens=path["tokens"], num_threads=threads)
    except LocalSpeechError:
        raise
    except Exception as error:  # sherpa-onnx raises RuntimeError for files it cannot read
        _LOG.warning("audio.local_speech: could not load %s", spec.id, exc_info=True)
        raise LocalSpeechError(f"The speech model '{spec.name}' could not be loaded: {error}") from error
    raise LocalSpeechError(f"Unknown local speech model type '{spec.kind}'.")


# --- models the user put in the folder -----------------------------------------------------------


def _choose(files: list[str], *needles: str, exclude: tuple[str, ...] = ()) -> str | None:
    """The model file whose name has every needle, preferring the smaller int8 variant."""
    matches = [
        name for name in files
        if name.lower().endswith(_MODEL_SUFFIXES)
        and all(needle in name.lower() for needle in needles)
        and not any(word in name.lower() for word in exclude)
    ]
    matches.sort(key=lambda name: ("int8" not in name.lower(), name.lower()))
    return matches[0] if matches else None


def _roles_for(kind: str, files: list[str]) -> tuple[tuple[str, str], ...] | None:
    tokens = next((n for n in files if n.lower() == "tokens.txt"), None) or next(
        (n for n in sorted(files) if n.lower().endswith("tokens.txt")), None)
    if tokens is None:
        return None
    wanted: dict[str, str | None]
    if kind == "transducer":
        wanted = {"encoder": _choose(files, "encoder"), "decoder": _choose(files, "decoder"),
                  "joiner": _choose(files, "joiner")}
    elif kind == "moonshine":
        wanted = {"preprocessor": _choose(files, "preprocess"), "encoder": _choose(files, "encode"),
                  "uncached_decoder": _choose(files, "uncached"),
                  "cached_decoder": _choose(files, "cached", exclude=("uncached",))}
    elif kind == "moonshine_v2":
        wanted = {"encoder": _choose(files, "encoder"), "decoder": _choose(files, "decoder")}
    elif kind == "whisper":
        wanted = {"encoder": _choose(files, "encoder"), "decoder": _choose(files, "decoder")}
    elif kind in ("nemo_ctc", "sense_voice", "paraformer"):
        wanted = {"model": _choose(files, "model") or _choose(files, "")}
    else:
        return None
    if any(value is None for value in wanted.values()):
        return None
    return tuple((role, str(name)) for role, name in wanted.items()) + (("tokens", tokens),)


def _guess_kind(folder_name: str, files: list[str]) -> str | None:
    lowered = [name.lower() for name in files]
    if any("joiner" in name for name in lowered):
        return "transducer"
    if any("preprocess" in name for name in lowered) and any("uncached" in name for name in lowered):
        return "moonshine"
    if any(name.startswith("encoder_model") for name in lowered) and any(
            name.startswith("decoder_model_merged") for name in lowered):
        return "moonshine_v2"
    if any("encoder" in name for name in lowered) and any("decoder" in name for name in lowered):
        return "whisper"
    # One model file plus tokens: several families look alike, so the folder name decides.
    name = folder_name.lower()
    if "sense" in name:
        return "sense_voice"
    if "paraformer" in name:
        return "paraformer"
    if any(word in name for word in ("nemo", "parakeet", "ctc", "conformer", "fast-conformer")):
        return "nemo_ctc"
    return None


def detect_custom_model(folder: Path) -> LocalSpeechSpec | None:
    """Recognise a sherpa-onnx model folder by the files in it, or None.

    An optional ``model.json`` can set ``name``, ``description``, ``type`` and ``language``;
    ``type`` is the only way to name a model whose files do not say what it is.
    """
    try:
        files = sorted(entry.name for entry in folder.iterdir() if entry.is_file())
    except OSError:
        return None
    manifest: dict[str, Any] = {}
    if _MANIFEST_FILE in files:
        try:
            loaded = json.loads((folder / _MANIFEST_FILE).read_text("utf-8"))
            manifest = loaded if isinstance(loaded, dict) else {}
        except (OSError, ValueError):
            _LOG.warning("audio.local_speech: ignoring unreadable %s in %s", _MANIFEST_FILE, folder)
    declared = manifest.get("type")
    kind = declared if isinstance(declared, str) and declared else _guess_kind(folder.name, files)
    if kind is None:
        return None
    roles = _roles_for(kind, files)
    if roles is None:
        return None
    size = 0
    for _, name in roles:
        try:
            size += (folder / name).stat().st_size
        except OSError:
            return None
    language = manifest.get("language")
    if not isinstance(language, str):
        # Whisper's ".en" models only know English. Anything else is left to detect the language.
        language = "en" if re.search(r"\.en(?![a-z])", folder.name.lower()) else ""
    name = manifest.get("name")
    description = manifest.get("description")
    return LocalSpeechSpec(
        id=f"{CUSTOM_PREFIX}{folder.name}",
        name=name.strip() if isinstance(name, str) and name.strip() else folder.name,
        description=description if isinstance(description, str) and description.strip()
        else "Added to the speech models folder.",
        kind=kind,
        roles=roles,
        max_seconds={"whisper": 28.0, "moonshine": 30.0, "moonshine_v2": 30.0}.get(kind, 600.0),
        archive_bytes=size,
        languages=(language,) if language else (),
        language=language,
        folder=folder.name,
        custom=True,
    )


def decode_wav(audio: bytes) -> tuple[Any, int]:
    """16-bit PCM WAV bytes as mono float samples in [-1, 1] and the sample rate."""
    import numpy

    try:
        with wave.open(io.BytesIO(audio)) as reader:
            channels, width = reader.getnchannels(), reader.getsampwidth()
            rate, frames = reader.getframerate(), reader.readframes(reader.getnframes())
    except (wave.Error, EOFError) as error:
        raise LocalSpeechError(
            "Local speech-to-text reads WAV recordings only (16-bit PCM).", 415
        ) from error
    if width != 2:
        raise LocalSpeechError("Local speech-to-text reads 16-bit PCM WAV recordings only.", 415)
    if not _SAMPLE_RATE_LIMITS[0] <= rate <= _SAMPLE_RATE_LIMITS[1] or channels < 1:
        raise LocalSpeechError("The recording's sample rate is not supported.", 415)
    samples = numpy.frombuffer(frames, dtype=numpy.int16).astype(numpy.float32) / 32768.0
    if channels > 1:
        usable = len(samples) - len(samples) % channels
        samples = samples[:usable].reshape(-1, channels).mean(axis=1)
    return samples, rate


def _safe_remove(path: Path) -> None:
    try:
        if path.is_dir():
            shutil.rmtree(path)
        elif path.exists():
            path.unlink()
    except OSError:
        _LOG.warning("audio.local_speech: could not remove %s", path, exc_info=True)


class LocalSpeech:
    """Catalogue, downloads, selection and inference for the local speech models."""

    def __init__(
        self,
        directory: Path | str,
        *,
        http_client: Callable[[], httpx.AsyncClient] | None = None,
        recognizer_factory: Callable[[LocalSpeechSpec, Path], Any] | None = None,
        models: tuple[LocalSpeechSpec, ...] | None = None,
    ) -> None:
        self._directory = Path(directory)
        self._http_client = http_client or (lambda: httpx.AsyncClient(
            timeout=httpx.Timeout(30.0, read=60.0), follow_redirects=True
        ))
        self._recognizer_factory = recognizer_factory or _build_recognizer
        self._catalogue = {
            spec.id: spec for spec in (LOCAL_SPEECH_MODELS if models is None else models)
        }
        self._tasks: dict[str, asyncio.Task[None]] = {}
        self._progress: dict[str, dict[str, Any]] = {}
        self._recognizers: dict[str, Any] = {}
        self._decode_lock = threading.Lock()

    # --- state ----------------------------------------------------------------------------

    @property
    def directory(self) -> Path:
        return self._directory

    @property
    def available(self) -> bool:
        """False when the sherpa-onnx library is missing, so downloads would be useless."""
        return sherpa_installed() or self._recognizer_factory is not _build_recognizer

    def _custom_models(self) -> dict[str, LocalSpeechSpec]:
        """Folders the user added. Read afresh each time, so a new one shows up at once."""
        found: dict[str, LocalSpeechSpec] = {}
        try:
            entries = sorted(self._directory.iterdir())
        except OSError:
            return found
        for entry in entries:
            name = entry.name
            if (not entry.is_dir() or name.startswith(".") or name in self._catalogue
                    or name.endswith((".part", ".unpacking"))):
                continue
            spec = detect_custom_model(entry)
            if spec is not None:
                found[spec.id] = spec
        return found

    def _all_models(self) -> dict[str, LocalSpeechSpec]:
        return {**self._catalogue, **self._custom_models()}

    def spec(self, model_id: str) -> LocalSpeechSpec | None:
        return self._all_models().get(model_id)

    def _model_directory(self, spec: LocalSpeechSpec) -> Path:
        return self._directory / (spec.folder or spec.id)

    def is_ready(self, spec: LocalSpeechSpec) -> bool:
        if spec.custom:
            return True  # found by its files, so there is nothing to download
        return (self._model_directory(spec) / _READY_MARKER).is_file()

    def _selected_in(self, models: dict[str, LocalSpeechSpec]) -> str | None:
        try:
            value = json.loads((self._directory / _SELECTION_FILE).read_text("utf-8")).get("selected")
        except (OSError, ValueError, AttributeError):
            return None
        return value if isinstance(value, str) and value in models else None

    @property
    def selected_id(self) -> str | None:
        return self._selected_in(self._all_models())

    def _store_selection(self, model_id: str | None) -> None:
        self._directory.mkdir(parents=True, exist_ok=True)
        target = self._directory / _SELECTION_FILE
        scratch = target.with_suffix(".tmp")
        scratch.write_text(json.dumps({"selected": model_id}), "utf-8")
        scratch.replace(target)

    def snapshot(self) -> dict[str, Any]:
        models = self._all_models()
        entries = []
        for spec in models.values():
            ready = self.is_ready(spec)
            progress = self._progress.get(spec.id) or {}
            state = "ready" if ready else progress.get("state", "notInstalled")
            entries.append({
                "id": spec.id,
                "name": spec.name,
                "description": spec.description,
                "languages": list(spec.languages),
                "sizeBytes": spec.archive_bytes,
                "custom": spec.custom,
                "state": state,
                "progress": 1.0 if ready else progress.get("fraction", 0.0),
                "error": None if ready else progress.get("error"),
            })
        return {
            "available": self.available,
            "selectedId": self._selected_in(models),
            "directory": str(self._directory),
            "models": entries,
        }

    # --- selection and downloads ----------------------------------------------------------

    def select(self, model_id: str | None) -> None:
        """Make ``model_id`` the dictation model (None clears it). It does not download."""
        if model_id is None:
            self._store_selection(None)
            return
        if model_id not in self._all_models():
            raise LocalSpeechError(f"Unknown local speech model '{model_id}'.", 404)
        self._store_selection(model_id)

    def download(self, model_id: str) -> None:
        """Start downloading a catalogue model. Nothing happens if it is already here."""
        spec = self._all_models().get(model_id)
        if spec is None:
            raise LocalSpeechError(f"Unknown local speech model '{model_id}'.", 404)
        if spec.custom or self.is_ready(spec):
            return
        if not self.available:
            raise LocalSpeechError(
                "Local speech-to-text needs the sherpa-onnx package, which is not installed.", 501
            )
        self._start_download(spec)

    def _start_download(self, spec: LocalSpeechSpec) -> None:
        running = self._tasks.get(spec.id)
        if running is not None and not running.done():
            return
        self._progress[spec.id] = {"state": "downloading", "fraction": 0.0}
        self._tasks[spec.id] = asyncio.get_running_loop().create_task(
            self._download(spec), name=f"local-speech-download-{spec.id}"
        )

    async def remove(self, model_id: str) -> None:
        spec = self._all_models().get(model_id)
        if spec is None:
            raise LocalSpeechError(f"Unknown local speech model '{model_id}'.", 404)
        if spec.custom:
            raise LocalSpeechError(
                "This model was added to the folder by hand. Delete its folder to remove it.", 409
            )
        task = self._tasks.pop(model_id, None)
        if task is not None and not task.done():
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)
        self._progress.pop(model_id, None)
        self._recognizers.pop(model_id, None)
        await asyncio.to_thread(_safe_remove, self._model_directory(spec))
        await asyncio.to_thread(_safe_remove, self._directory / f"{spec.id}.part")

    async def aclose(self) -> None:
        tasks = [task for task in self._tasks.values() if not task.done()]
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)

    async def _download(self, spec: LocalSpeechSpec) -> None:
        progress = self._progress[spec.id]
        partial = self._directory / f"{spec.id}.part"
        try:
            self._directory.mkdir(parents=True, exist_ok=True)
            free = shutil.disk_usage(self._directory).free
            if free < spec.archive_bytes * 3:
                raise LocalSpeechError("There is not enough free disk space for this model.", 507)
            digest = hashlib.sha256()
            received = 0
            async with self._http_client() as client:
                async with client.stream("GET", spec.archive) as response:
                    if response.status_code >= 400:
                        raise LocalSpeechError(
                            f"The download server returned {response.status_code}.", 502
                        )
                    total = int(response.headers.get("content-length") or spec.archive_bytes)
                    with partial.open("wb") as output:
                        async for chunk in response.aiter_bytes(_CHUNK_BYTES):
                            output.write(chunk)
                            digest.update(chunk)
                            received += len(chunk)
                            progress["fraction"] = min(0.95, 0.95 * received / max(total, 1))
            if digest.hexdigest() != spec.sha256:
                raise LocalSpeechError(
                    "The downloaded model did not match its checksum and was discarded.", 502
                )
            progress.update(state="extracting", fraction=0.95)
            await asyncio.to_thread(self._unpack, spec, partial)
            progress.clear()
            _LOG.info("audio.local_speech: model %s is ready", spec.id)
        except asyncio.CancelledError:
            raise
        except LocalSpeechError as error:
            _LOG.warning("audio.local_speech: download of %s failed: %s", spec.id, error)
            progress.update(state="error", error=str(error), fraction=0.0)
        except (httpx.HTTPError, OSError, tarfile.TarError, EOFError) as error:
            _LOG.warning("audio.local_speech: download of %s failed", spec.id, exc_info=True)
            progress.update(state="error", error=f"The download failed: {error}", fraction=0.0)
        finally:
            await asyncio.to_thread(_safe_remove, partial)

    def _unpack(self, spec: LocalSpeechSpec, archive: Path) -> None:
        """Keep only the named files, from anywhere in the archive, by file name alone."""
        wanted = set(spec.files)
        target = self._model_directory(spec)
        scratch = self._directory / f"{spec.id}.unpacking"
        _safe_remove(scratch)
        scratch.mkdir(parents=True)
        found: set[str] = set()
        try:
            with tarfile.open(archive, "r:bz2") as bundle:
                for member in bundle:
                    name = Path(member.name).name
                    if not member.isfile() or name not in wanted or name in found:
                        continue
                    source = bundle.extractfile(member)
                    if source is None:
                        continue
                    with source, (scratch / name).open("wb") as output:
                        shutil.copyfileobj(source, output)
                    found.add(name)
            missing = wanted - found
            if missing:
                raise LocalSpeechError(
                    f"The model archive is missing {', '.join(sorted(missing))}.", 502
                )
            (scratch / _READY_MARKER).write_text("ok", "utf-8")
            _safe_remove(target)
            scratch.replace(target)
        finally:
            _safe_remove(scratch)

    # --- the virtual model ----------------------------------------------------------------

    def ready_spec(self) -> LocalSpeechSpec | None:
        """The selected model, once it is on this machine."""
        models = self._all_models()
        selected = self._selected_in(models)
        spec = models.get(selected) if selected else None
        return spec if spec is not None and self.is_ready(spec) else None

    def virtual_config(self) -> ModelConfig | None:
        spec = self.ready_spec()
        if spec is None:
            return None
        return ModelConfig(
            id=LOCAL_MODEL_ID, provider=LOCAL_PROVIDER, model=spec.id,
            extra={"capabilities": {"speech_to_text": True, "chat": False}},
        )

    def model_dto(self) -> ModelDto | None:
        spec = self.ready_spec()
        if spec is None:
            return None
        return ModelDto(
            id=LOCAL_MODEL_ID,
            name=f"{spec.name} (on this device)",
            provider=LOCAL_PROVIDER,
            description="Runs inside the engine. Recordings never leave this machine.",
            capabilities=ModelCapabilities(
                chat=False, tool_calling=False, speech_to_text=True, sources=["local"]
            ),
        )

    # --- inference ------------------------------------------------------------------------

    async def transcribe(self, model_id: str, audio: bytes) -> str:
        spec = self._all_models().get(model_id)
        if spec is None or not self.is_ready(spec):
            raise LocalSpeechError(
                "The local speech model is not downloaded yet. Check Settings, Audio.", 409
            )
        return await asyncio.to_thread(self._transcribe_blocking, spec, audio)

    def _transcribe_blocking(self, spec: LocalSpeechSpec, audio: bytes) -> str:
        samples, rate = decode_wav(audio)
        if len(samples) == 0:
            return ""
        with self._decode_lock:
            recognizer = self._recognizers.get(spec.id)
            if recognizer is None:
                recognizer = self._recognizer_factory(spec, self._model_directory(spec))
                self._recognizers[spec.id] = recognizer
            piece = max(int(spec.max_seconds * rate), rate)
            texts: list[str] = []
            for start in range(0, len(samples), piece):
                stream = recognizer.create_stream()
                stream.accept_waveform(rate, samples[start:start + piece])
                recognizer.decode_stream(stream)
                text = str(stream.result.text).strip()
                if text:
                    texts.append(text)
        return " ".join(texts)
