"""Speech-to-text, text-to-speech and the realtime speech bridge."""

from .local_speech import LOCAL_MODEL_ID, LocalSpeech, LocalSpeechError
from .routes import audio_routes
from .services import AudioServiceError, AudioServices

__all__ = [
    "AudioServiceError",
    "AudioServices",
    "LOCAL_MODEL_ID",
    "LocalSpeech",
    "LocalSpeechError",
    "audio_routes",
]
