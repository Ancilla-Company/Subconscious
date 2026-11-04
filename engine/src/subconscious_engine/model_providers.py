"""Which pydantic-ai model class serves a configured provider.

A model configuration names a provider ("OpenAI", "Groq", "LM Studio", "Custom" ...) and may
carry an explicit ``api_type``, the wire protocol of its endpoint. The API type decides the
pydantic-ai model class; the provider name only supplies defaults (the usual base URL, whether
a key is expected). Unknown provider names work as long as the user picks an API type and a
base URL, so a new service never needs an engine release.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Any

from pydantic_ai.models import Model

OPENAI = "openai"  # OpenAI chat completions, also spoken by most third-party hosts
ANTHROPIC = "anthropic"
GOOGLE = "google"
GROQ = "groq"
MISTRAL = "mistral"
COHERE = "cohere"
BEDROCK = "bedrock"

API_TYPES: tuple[str, ...] = (OPENAI, ANTHROPIC, GOOGLE, GROQ, MISTRAL, COHERE, BEDROCK)
# What a user may choose for a service the catalogue does not know: it needs a base URL,
# which only the OpenAI and Anthropic style clients accept.
CUSTOM_API_TYPES: tuple[str, ...] = (OPENAI, ANTHROPIC)


@dataclass(frozen=True, slots=True)
class ProviderSpec:
    api_type: str
    base_url: str | None = None
    requires_key: bool = True


def normalize(name: str) -> str:
    """"LM Studio", "lm_studio" and "lmstudio" style names compare equal after this."""
    return re.sub(r"[^a-z0-9]+", "-", name.casefold()).strip("-")


def _openai_host(base_url: str | None = None, *, key: bool = True) -> ProviderSpec:
    return ProviderSpec(OPENAI, base_url, key)


_PROVIDERS: dict[str, ProviderSpec] = {
    "openai": _openai_host(),
    "openrouter": _openai_host("https://openrouter.ai/api/v1"),
    "xai": _openai_host("https://api.x.ai/v1"),
    "deepseek": _openai_host("https://api.deepseek.com"),
    "cerebras": _openai_host("https://api.cerebras.ai/v1"),
    "perplexity": _openai_host("https://api.perplexity.ai"),
    "together": _openai_host("https://api.together.xyz/v1"),
    "together-ai": _openai_host("https://api.together.xyz/v1"),
    "fireworks": _openai_host("https://api.fireworks.ai/inference/v1"),
    "fireworks-ai": _openai_host("https://api.fireworks.ai/inference/v1"),
    "hugging-face": _openai_host("https://router.huggingface.co/v1"),
    "huggingface": _openai_host("https://router.huggingface.co/v1"),
    "github-models": _openai_host("https://models.github.ai/inference"),
    "ollama": _openai_host("http://localhost:11434/v1", key=False),
    "lm-studio": _openai_host("http://localhost:1234/v1", key=False),
    "lmstudio": _openai_host("http://localhost:1234/v1", key=False),
    "vllm": _openai_host(key=False),
    "litellm": _openai_host(),
    # Local OpenAI-compatible speech servers expose /audio/transcriptions and /audio/speech,
    # so AudioServices talks to them unchanged; only the base URL differs from the cloud.
    "faster-whisper-server": _openai_host("http://localhost:8000/v1", key=False),
    "faster-whisper": _openai_host("http://localhost:8000/v1", key=False),
    "speaches": _openai_host("http://localhost:8000/v1", key=False),
    "localai": _openai_host("http://localhost:8080/v1", key=False),
    "local": _openai_host(key=False),
    "custom": _openai_host(),
    "openai-compatible": _openai_host(),
    "azure-ai-foundry": _openai_host(),
    "azure-openai": _openai_host(),
    "anthropic": ProviderSpec(ANTHROPIC),
    "google": ProviderSpec(GOOGLE),
    "google-gemini": ProviderSpec(GOOGLE),
    "gemini": ProviderSpec(GOOGLE),
    "groq": ProviderSpec(GROQ),
    "mistral": ProviderSpec(MISTRAL),
    "mistral-ai": ProviderSpec(MISTRAL),
    "cohere": ProviderSpec(COHERE),
    "bedrock": ProviderSpec(BEDROCK),
    "amazon-bedrock": ProviderSpec(BEDROCK),
}


@dataclass(frozen=True, slots=True)
class BuiltinProvider:
    """A provider the engine can run without the catalogue, as the settings editor lists it."""

    key: str
    display_name: str
    aliases: tuple[str, ...] = ()

    @property
    def spec(self) -> ProviderSpec:
        return _PROVIDERS[self.key]


# The order is the order of the editor's provider list. ``key`` is the catalogue slug where
# the catalogue has the provider. Every display name and alias must normalize to a key of
# ``_PROVIDERS`` so a saved configuration keeps working; a test enforces it.
BUILTIN_PROVIDERS: tuple[BuiltinProvider, ...] = (
    BuiltinProvider("openai", "OpenAI"),
    BuiltinProvider("anthropic", "Anthropic"),
    BuiltinProvider("google", "Google Gemini", ("gemini", "google-gemini")),
    BuiltinProvider("mistral", "Mistral AI", ("mistral-ai",)),
    BuiltinProvider("xai", "xAI"),
    BuiltinProvider("deepseek", "DeepSeek"),
    BuiltinProvider("groq", "Groq"),
    BuiltinProvider("cohere", "Cohere"),
    BuiltinProvider("cerebras", "Cerebras"),
    BuiltinProvider("perplexity", "Perplexity"),
    BuiltinProvider("together", "Together AI", ("together-ai",)),
    BuiltinProvider("fireworks", "Fireworks AI", ("fireworks-ai",)),
    BuiltinProvider("openrouter", "OpenRouter"),
    BuiltinProvider("hugging-face", "Hugging Face", ("huggingface",)),
    BuiltinProvider("github-models", "GitHub Models"),
    BuiltinProvider("azure-ai-foundry", "Azure AI Foundry"),
    BuiltinProvider("bedrock", "Amazon Bedrock", ("amazon-bedrock",)),
    BuiltinProvider("litellm", "LiteLLM"),
    BuiltinProvider("ollama", "Ollama"),
    BuiltinProvider("lmstudio", "LM Studio", ("lm-studio",)),
    BuiltinProvider("vllm", "vLLM"),
    # Local speech-to-text / text-to-speech over the OpenAI audio protocol. "Speaches" is the
    # current name of the project formerly published as faster-whisper-server.
    BuiltinProvider(
        "speaches",
        "Speaches",
        ("faster-whisper", "faster-whisper-server"),
    ),
    BuiltinProvider("localai", "LocalAI"),
)
CUSTOM_DISPLAY_NAME = "Custom"


def known_provider(provider: str) -> ProviderSpec | None:
    return _PROVIDERS.get(normalize(provider))


def provider_spec(provider: str, api_type: str | None = None) -> ProviderSpec | None:
    """The effective spec for a provider name and an optional explicit API type.

    An explicit type wins over the name. ``None`` means the provider is unknown and no type
    was given, which the caller reports as unsupported.
    """
    known = known_provider(provider)
    chosen = normalize(api_type) if api_type and api_type.strip() else None
    if chosen is None:
        return known
    if chosen not in API_TYPES:
        raise ValueError(
            f"Unsupported API type '{api_type}'. Choose one of: {', '.join(API_TYPES)}."
        )
    if known is not None and known.api_type == chosen:
        return known
    return ProviderSpec(chosen)


def configured_api_type(extra: dict[str, Any] | None) -> str | None:
    value = (extra or {}).get("api_type")
    return value if isinstance(value, str) and value.strip() else None


def build_model(config: Any) -> Model:
    """Build the pydantic-ai model for a resolved ``ModelConfig`` (Bedrock excluded)."""
    spec = provider_spec(config.provider, configured_api_type(config.extra))
    if spec is None:
        raise ValueError(
            f"Unsupported Pydantic AI provider: {config.provider}. "
            "Choose an API type (OpenAI or Anthropic compatible) and a base URL."
        )
    base_url = (config.base_url or "").strip() or spec.base_url
    key = (config.api_key or "").strip() or None
    name = config.model

    if spec.api_type == OPENAI:
        if not base_url and normalize(config.provider) != "openai":
            raise ValueError(
                f"Provider '{config.provider}' requires an OpenAI-compatible base URL."
            )
        from pydantic_ai.models.openai import OpenAIChatModel
        from pydantic_ai.providers.openai import OpenAIProvider

        return OpenAIChatModel(
            name, provider=OpenAIProvider(base_url=base_url, api_key=key or "not-required")
        )
    if spec.api_type == ANTHROPIC:
        from pydantic_ai.models.anthropic import AnthropicModel
        from pydantic_ai.providers.anthropic import AnthropicProvider

        return AnthropicModel(name, provider=AnthropicProvider(api_key=key, base_url=base_url))
    if spec.api_type == GOOGLE:
        from pydantic_ai.models.google import GoogleModel
        from pydantic_ai.providers.google import GoogleProvider

        return GoogleModel(name, provider=GoogleProvider(api_key=key))
    if spec.api_type == GROQ:
        from pydantic_ai.models.groq import GroqModel
        from pydantic_ai.providers.groq import GroqProvider

        return GroqModel(name, provider=GroqProvider(api_key=key, base_url=base_url))
    if spec.api_type == MISTRAL:
        from pydantic_ai.models.mistral import MistralModel
        from pydantic_ai.providers.mistral import MistralProvider

        return MistralModel(name, provider=MistralProvider(api_key=key, base_url=base_url))
    if spec.api_type == COHERE:
        from pydantic_ai.models.cohere import CohereModel
        from pydantic_ai.providers.cohere import CohereProvider

        return CohereModel(name, provider=CohereProvider(api_key=key))
    raise ValueError(f"API type '{spec.api_type}' is not handled by build_model.")
