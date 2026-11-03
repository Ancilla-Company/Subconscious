"""Provider registry, input modes, the catalogue client and the catalogue routes."""

from __future__ import annotations

import asyncio
import json
from types import SimpleNamespace

import httpx
import pytest
from httpx import ASGITransport, AsyncClient

from subconscious_engine.agents import AgentManager
from subconscious_engine.api import create_app
from subconscious_engine.auth import EngineAuthToken
from subconscious_engine.capabilities import (
    CapabilityResolver,
    ModelCapabilities,
    adapt_remote_payload,
    heuristic_capabilities,
)
from subconscious_engine.catalog import (
    CatalogClient,
    CatalogUnavailable,
    capabilities_from_catalog,
)
from subconscious_engine.configuration.models import ModelConfig, ModelConfigurationDto
from subconscious_engine.model_providers import (
    BUILTIN_PROVIDERS,
    CUSTOM_DISPLAY_NAME,
    known_provider,
    provider_spec,
)
from subconscious_engine.storage import Database


def run(coro):
    return asyncio.run(coro)


# --- the registry: every dropdown provider can run a chat -----------------------------------

DROPDOWN_PROVIDERS = [
    "Anthropic", "Bedrock", "Cerebras", "Cohere", "Gemini", "Groq", "Hugging Face", "Mistral",
    "OpenAI", "OpenRouter", "xAI", "Azure AI Foundry", "DeepSeek", "Fireworks AI",
    "GitHub Models", "LiteLLM", "Ollama", "Custom", "LM Studio", "Perplexity", "Together AI",
]


@pytest.mark.parametrize("provider", DROPDOWN_PROVIDERS)
def test_every_provider_in_the_settings_dropdown_builds_a_model(provider):
    config = ModelConfig(
        id="x", provider=provider, model="m", api_key="key",
        base_url="http://localhost:1/v1", region="us-east-1",
    )
    assert AgentManager._model(config) is not None


@pytest.mark.parametrize(
    ("provider", "expected"),
    [
        ("Anthropic", "AnthropicModel"), ("Gemini", "GoogleModel"), ("Groq", "GroqModel"),
        ("Mistral", "MistralModel"), ("Cohere", "CohereModel"), ("xAI", "OpenAIChatModel"),
        ("LM Studio", "OpenAIChatModel"), ("Bedrock", "BedrockConverseModel"),
    ],
)
def test_providers_use_their_native_client_or_the_openai_client(provider, expected):
    config = ModelConfig(id="x", provider=provider, model="m", api_key="k",
                         base_url="http://localhost:1/v1", region="us-east-1")
    assert type(AgentManager._model(config)).__name__ == expected


def test_a_custom_endpoint_follows_its_explicit_api_type():
    anthropic_like = ModelConfig(
        id="x", provider="My gateway", model="m", api_key="k",
        base_url="https://gateway.example/anthropic", extra={"api_type": "anthropic"},
    )
    assert type(AgentManager._model(anthropic_like)).__name__ == "AnthropicModel"
    openai_like = ModelConfig(
        id="x", provider="My gateway", model="m", api_key="k",
        base_url="https://gateway.example/v1", extra={"api_type": "openai"},
    )
    assert type(AgentManager._model(openai_like)).__name__ == "OpenAIChatModel"


def test_unknown_provider_without_an_api_type_is_reported_clearly():
    with pytest.raises(ValueError, match="Unsupported Pydantic AI provider: Acme"):
        AgentManager._model(ModelConfig(id="x", provider="Acme", model="m", api_key="k"))
    with pytest.raises(ValueError, match="Unsupported API type"):
        provider_spec("Acme", "carrier-pigeon")


def test_an_openai_compatible_host_needs_a_base_url():
    with pytest.raises(ValueError, match="requires an OpenAI-compatible base URL"):
        AgentManager._model(ModelConfig(id="x", provider="Custom", model="m", api_key="k"))


# --- input modes ---------------------------------------------------------------------------


def test_text_is_always_an_input_mode_and_never_depends_on_flags():
    assert ModelCapabilities().input_modes == ["text"]
    assert ModelCapabilities(vision=False, audio_input=False).input_modes == ["text"]
    everything = ModelCapabilities(vision=True, audio_input=True, video_input=True, file_input=True)
    assert everything.input_modes == ["text", "image", "audio", "video", "document"]


def test_accepts_maps_media_types_to_modes():
    caps = ModelCapabilities(vision=True, file_input=True)
    assert caps.accepts("image/png") and caps.accepts("application/pdf")
    assert caps.accepts("text/markdown") and caps.accepts("application/json")
    assert not caps.accepts("audio/wav") and not caps.accepts("video/mp4")
    assert not ModelCapabilities().accepts("image/jpeg; charset=binary")


def test_input_modes_are_in_the_api_json():
    payload = heuristic_capabilities("google", "gemini-2.5-flash").model_dump(mode="json", by_alias=True)
    assert payload["inputModes"] == ["text", "image", "audio", "video", "document"]
    assert payload["videoInput"] is True and payload["fileInput"] is True


def test_remote_payloads_with_video_and_file_modalities_set_the_new_flags():
    caps = adapt_remote_payload({"modalities": {"input": ["text", "image", "video", "file"]}})
    assert caps.vision and caps.video_input and caps.file_input and not caps.audio_input
    assert caps.input_modes == ["text", "image", "video", "document"]


def test_user_override_of_the_new_flags_wins():
    override = ModelCapabilities.from_override({"videoInput": True, "file_input": False})
    assert override.video_input is True and override.file_input is False
    assert override.sources == ["override"]


# --- catalogue → capabilities ---------------------------------------------------------------


def test_catalogue_entries_become_capabilities_without_touching_chat_or_voice_flags():
    caps = capabilities_from_catalog({
        "model_type": "chat", "input_modalities": ["text", "image", "file"],
        "output_modalities": ["text"], "capabilities": {"tool_calling": True},
    })
    assert caps.vision and caps.file_input and caps.tool_calling
    assert caps.audio_input is False and caps.video_input is False and caps.audio_output is False
    assert caps.chat is None and caps.speech_to_text is None and caps.realtime is None
    assert caps.sources == ["catalogue"]
    assert capabilities_from_catalog({"model_type": "embedding", "input_modalities": ["text"]}) is None
    assert capabilities_from_catalog({"model_type": "chat"}) is None


# --- the catalogue client -------------------------------------------------------------------

PROVIDERS = {
    "catalog_version": "v1",
    "providers": [
        {"slug": "openai", "display_name": "OpenAI", "kind": "first_party", "protocol": "openai_compat",
         "base_url": "https://api.openai.com/v1", "requires_key": True, "docs_url": None, "model_count": 2},
        {"slug": "anthropic", "display_name": "Anthropic", "kind": "first_party", "protocol": "native",
         "base_url": "https://api.anthropic.com", "requires_key": True, "docs_url": None, "model_count": 1},
        {"slug": "openai-compatible", "display_name": "OpenAI-compatible (custom)", "kind": "local",
         "protocol": "openai_compat", "base_url": None, "requires_key": True, "docs_url": None, "model_count": 0},
        {"slug": "weird", "display_name": "Weird", "kind": "cloud", "protocol": "grpc",
         "base_url": None, "requires_key": True, "docs_url": None, "model_count": 0},
    ],
}


def provider_model(provider_id, *, inputs=("text",), model_type="chat", **extra):
    return {
        "provider_model_id": provider_id, "model_id": f"x/{provider_id}", "display_name": provider_id.upper(),
        "model_type": model_type, "input_modalities": list(inputs), "output_modalities": ["text"],
        "capabilities": {"tool_calling": True}, "context_window": 128000, "max_output_tokens": 4096,
        "tags": [], **extra,
    }


class FakeServer:
    """A stand-in for subconscious-server /llm."""

    def __init__(self):
        self.calls: list[str] = []
        self.down = False
        self.models = {
            "openai": [provider_model("gpt-4.1", inputs=("text", "image", "file")),
                       provider_model("whisper-1", inputs=("audio",), model_type="audio")],
            "anthropic": [provider_model("claude-sonnet-4", inputs=("text", "image", "file"))],
        }
        self.resolvable = {"llama-3": {"id": "meta/llama-3", "display_name": "Llama 3", "model_type": "chat",
                                       "input_modalities": ["text"], "output_modalities": ["text"],
                                       "capabilities": {}, "context_window": 8192, "max_output_tokens": None,
                                       "tags": []}}

    def handler(self, request: httpx.Request) -> httpx.Response:
        self.calls.append(f"{request.method} {request.url.path}?{request.url.query.decode()}")
        if self.down:
            raise httpx.ConnectError("offline")
        path = request.url.path
        if path == "/llm/providers":
            if request.headers.get("if-none-match") == '"v1"':
                return httpx.Response(304, headers={"ETag": '"v1"'})
            return httpx.Response(200, json=PROVIDERS, headers={"ETag": '"v1"'})
        if path.startswith("/llm/providers/") and path.endswith("/models"):
            slug = path.split("/")[3]
            if slug not in self.models:
                return httpx.Response(404)
            wanted = request.url.params.get_list("input")
            q = (request.url.params.get("q") or "").casefold()
            rows = [m for m in self.models[slug]
                    if set(wanted) <= set(m["input_modalities"]) and q in m["provider_model_id"].casefold()]
            return httpx.Response(200, json={"catalog_version": "v1", "provider": slug,
                                             "total": len(rows), "models": rows})
        if path == "/llm/resolve" and request.method == "POST":
            ids = json.loads(request.content)["model_ids"]
            results = [{"provider_model_id": i, "match": "exact" if i in self.resolvable else None,
                        "model": self.resolvable.get(i)} for i in ids]
            return httpx.Response(200, json={"catalog_version": "v1", "results": results})
        return httpx.Response(404)


def catalog_for(server: FakeServer, **kwargs) -> CatalogClient:
    client = httpx.AsyncClient(transport=httpx.MockTransport(server.handler))
    return CatalogClient("https://catalog.example", client=client, **kwargs)


def test_client_caches_and_revalidates_with_the_etag():
    server = FakeServer()
    now = [0.0]

    async def scenario():
        catalog = catalog_for(server, ttl_seconds=60, clock=lambda: now[0])
        await catalog.providers()
        await catalog.providers()
        assert len(server.calls) == 1  # inside the ttl
        now[0] = 120
        again = await catalog.providers()
        assert len(server.calls) == 2 and again["catalog_version"] == "v1"  # 304 → cached body

    run(scenario())


def test_client_serves_stale_data_when_the_server_goes_away_and_backs_off():
    server = FakeServer()
    now = [0.0]

    async def scenario():
        catalog = catalog_for(server, ttl_seconds=10, failure_ttl_seconds=60, clock=lambda: now[0])
        await catalog.providers()
        server.down = True
        now[0] = 100
        assert (await catalog.providers())["catalog_version"] == "v1"
        before = len(server.calls)
        await catalog.providers()
        assert len(server.calls) == before  # backed off, no second timeout
        with pytest.raises(CatalogUnavailable):
            await catalog.provider_models("openai")  # nothing cached for this one

    run(scenario())


def test_cache_survives_a_restart(tmp_path):
    server = FakeServer()
    cache = tmp_path / "catalog.json"

    async def scenario():
        await catalog_for(server, cache_file=cache).providers()
        server.down = True
        revived = catalog_for(server, cache_file=cache)
        assert (await revived.providers())["providers"][0]["slug"] == "openai"

    run(scenario())


def test_lookup_finds_a_model_by_its_provider_id_and_maps_aliases():
    server = FakeServer()

    async def scenario():
        catalog = catalog_for(server)
        gpt = await catalog.lookup("OpenAI", "gpt-4.1")
        assert gpt.input_modes == ["text", "image", "document"]
        claude = await catalog.lookup("Anthropic", "claude-sonnet-4")
        assert claude.vision is True
        assert await catalog.lookup("OpenAI", "no-such-model") is None
        # a host the catalogue does not list falls back to cross-provider matching
        generic = await catalog.lookup("Some Gateway", "llama-3")
        assert generic is not None and generic.vision is False

    run(scenario())


def test_lookup_never_raises_when_the_catalogue_is_down():
    server = FakeServer()
    server.down = True

    async def scenario():
        assert await catalog_for(server).lookup("OpenAI", "gpt-4.1") is None

    run(scenario())


def test_resolver_layers_override_over_catalogue_over_heuristics():
    server = FakeServer()

    async def scenario():
        resolver = CapabilityResolver(catalogue=catalog_for(server))
        found = await resolver.resolve("OpenAI", "gpt-4.1")
        assert found.file_input is True and "catalogue" in found.sources
        corrected = await resolver.resolve("OpenAI", "gpt-4.1", {"vision": False})
        assert corrected.vision is False and corrected.sources[0] == "override"
        assert corrected.file_input is True  # the rest still comes from the catalogue
        down = CapabilityResolver(catalogue=catalog_for(FakeServer()))
        assert (await down.resolve("openai", "gpt-realtime")).realtime is True

    run(scenario())


# --- the routes -----------------------------------------------------------------------------


def make_store():
    config = ModelConfig(id="cfg1", provider="Custom", model="m", api_key="stored-secret",
                         base_url="http://endpoint.test/v1")

    async def resolve(identifier):
        return config if identifier == "cfg1" else None

    async def listing():
        return [ModelConfigurationDto(id="cfg1", provider="Custom", model="m", hasApiKey=True)]

    return SimpleNamespace(resolve=resolve, list=listing)


def build_app(tmp_path, server, probe_handler=None):
    app = create_app(
        Database(tmp_path / "t.db"), EngineAuthToken("tok"),
        model_configuration_store=make_store(),
        catalog_client=catalog_for(server) if server is not None else None,
    )
    if probe_handler is not None:
        app.state.probe_client = httpx.AsyncClient(transport=httpx.MockTransport(probe_handler))
    return app


def client_for(app):
    return AsyncClient(transport=ASGITransport(app=app), base_url="http://t",
                       headers={"Authorization": "Bearer tok"})


def test_providers_route_adds_the_api_type_and_hides_server_internals(tmp_path):
    async def scenario():
        async with client_for(build_app(tmp_path, FakeServer())) as http:
            body = (await http.get("/api/v1/catalog/providers")).json()
        by_slug = {p["slug"]: p for p in body["providers"]}
        assert by_slug["openai"]["apiType"] == "openai" and by_slug["openai"]["requiresKey"] is True
        assert by_slug["anthropic"]["apiType"] == "anthropic"
        assert "protocol" not in by_slug["openai"]  # the server's own field names are not exposed
        assert "catalog_version" not in body

    run(scenario())


def test_provider_models_route_returns_modes_and_filters_by_mode(tmp_path):
    async def scenario():
        async with client_for(build_app(tmp_path, FakeServer())) as http:
            everything = (await http.get("/api/v1/catalog/providers/openai/models")).json()
            images = (await http.get("/api/v1/catalog/providers/openai/models?input=image")).json()
            search = (await http.get("/api/v1/catalog/providers/openai/models?q=whisper")).json()
            missing = await http.get("/api/v1/catalog/providers/nope/models")
        gpt = next(m for m in everything["models"] if m["id"] == "gpt-4.1")
        assert gpt["inputModes"] == ["text", "image", "document"] and gpt["contextWindow"] == 128000
        assert [m["id"] for m in images["models"]] == ["gpt-4.1"]
        assert [m["id"] for m in search["models"]] == ["whisper-1"]
        assert missing.status_code == 404

    run(scenario())


def test_model_routes_report_503_when_the_catalogue_is_unavailable(tmp_path):
    server = FakeServer()
    server.down = True

    async def scenario():
        async with client_for(build_app(tmp_path, server)) as http:
            assert (await http.get("/api/v1/catalog/providers/openai/models")).status_code == 503
        async with client_for(build_app(tmp_path, None)) as http:
            assert (await http.get("/api/v1/catalog/providers/openai/models")).status_code == 503

    run(scenario())


def test_the_provider_list_survives_an_unreachable_catalogue(tmp_path):
    server = FakeServer()
    server.down = True

    async def scenario():
        for app in (build_app(tmp_path, server), build_app(tmp_path, None)):
            async with client_for(app) as http:
                body = (await http.get("/api/v1/catalog/providers")).json()
            assert body["catalogAvailable"] is False
            names = [p["displayName"] for p in body["providers"]]
            assert names[0] == "OpenAI" and names[-1] == "Custom"
            assert len(names) == len(BUILTIN_PROVIDERS) + 1

    run(scenario())


def test_the_provider_list_merges_catalogue_data_into_the_engines_providers(tmp_path):
    async def scenario():
        async with client_for(build_app(tmp_path, FakeServer())) as http:
            body = (await http.get("/api/v1/catalog/providers")).json()
        by_slug = {p["slug"]: p for p in body["providers"]}
        assert body["catalogAvailable"] is True and body["version"] == "v1"
        assert by_slug["openai"]["inCatalog"] is True and by_slug["openai"]["modelCount"] == 2
        # The engine can run Cohere although the catalogue does not list it.
        assert by_slug["cohere"]["inCatalog"] is False and by_slug["cohere"]["apiType"] == "cohere"
        assert by_slug["google"]["aliases"] == ["gemini", "google-gemini"]
        assert by_slug["ollama"]["requiresKey"] is False
        # The generic catalogue entry is replaced by Custom, and unsupported protocols are dropped.
        assert "openai-compatible" not in by_slug and "weird" not in by_slug
        assert by_slug["custom"]["apiType"] is None and by_slug["custom"]["aliases"] == ["openai-compatible"]
        assert list(by_slug).index("custom") == len(by_slug) - 1

    run(scenario())


def test_every_builtin_provider_name_and_alias_resolves_so_saved_configs_keep_working():
    for entry in BUILTIN_PROVIDERS:
        for name in (entry.key, entry.display_name, *entry.aliases):
            assert known_provider(name) is not None, name
    assert known_provider(CUSTOM_DISPLAY_NAME) is not None
    # Every name the settings editor offered before this change still resolves.
    for legacy in DROPDOWN_PROVIDERS:
        assert known_provider(legacy) is not None, legacy


def test_provider_models_accepts_the_name_a_configuration_stores(tmp_path):
    async def scenario():
        async with client_for(build_app(tmp_path, FakeServer())) as http:
            by_name = (await http.get("/api/v1/catalog/providers/OpenAI/models")).json()
            unlisted = await http.get("/api/v1/catalog/providers/Cohere/models")
        assert [m["id"] for m in by_name["models"]][0] == "gpt-4.1"
        assert unlisted.status_code == 404  # the catalogue does not list it

    run(scenario())


def test_resolve_route_enriches_ids(tmp_path):
    async def scenario():
        async with client_for(build_app(tmp_path, FakeServer())) as http:
            body = (await http.post("/api/v1/catalog/resolve",
                                    json={"provider": "Some Gateway", "modelIds": ["llama-3", "mystery"]})).json()
            bad = await http.post("/api/v1/catalog/resolve", json={"provider": "x"})
        hit, miss = body["results"]
        assert hit["match"] == "exact" and hit["model"]["inputModes"] == ["text"]
        assert miss["model"] is None
        assert bad.status_code == 400

    run(scenario())


def probe_server(seen: list[httpx.Request], *, status=200, payload=None):
    def handler(request: httpx.Request) -> httpx.Response:
        seen.append(request)
        if status != 200:
            return httpx.Response(status)
        return httpx.Response(200, json=payload if payload is not None else {
            "data": [{"id": "llama-3"}, {"id": "my-private-model"}]})

    return handler


def test_probe_lists_a_custom_endpoints_models_and_enriches_known_ones(tmp_path):
    seen: list[httpx.Request] = []

    async def scenario():
        app = build_app(tmp_path, FakeServer(), probe_server(seen))
        async with client_for(app) as http:
            response = await http.post("/api/v1/catalog/probe", json={
                "apiType": "openai", "baseUrl": "https://endpoint.test/v1/", "apiKey": "typed-secret"})
        body = response.json()
        assert response.status_code == 200 and body["total"] == 2
        known, unknown = body["models"]
        assert known["matched"] is True and known["inputModes"] == ["text"]
        assert unknown["matched"] is False and unknown["inputModes"] is None
        assert str(seen[0].url) == "https://endpoint.test/v1/models"
        assert seen[0].headers["authorization"] == "Bearer typed-secret"
        assert "typed-secret" not in response.text  # the key is never echoed

    run(scenario())


def test_probe_speaks_the_anthropic_protocol(tmp_path):
    seen: list[httpx.Request] = []

    async def scenario():
        app = build_app(tmp_path, FakeServer(), probe_server(seen, payload={"data": [{"id": "claude-x", "display_name": "Claude X"}]}))
        async with client_for(app) as http:
            body = (await http.post("/api/v1/catalog/probe", json={
                "apiType": "anthropic", "baseUrl": "https://gateway.test", "apiKey": "k"})).json()
        assert body["models"][0]["displayName"] == "Claude X"
        assert str(seen[0].url) == "https://gateway.test/v1/models"
        assert seen[0].headers["x-api-key"] == "k" and seen[0].headers["anthropic-version"]
        assert "authorization" not in seen[0].headers

    run(scenario())


def test_probe_uses_the_stored_key_of_an_existing_configuration(tmp_path):
    seen: list[httpx.Request] = []

    async def scenario():
        app = build_app(tmp_path, FakeServer(), probe_server(seen))
        async with client_for(app) as http:
            await http.post("/api/v1/catalog/probe", json={
                "apiType": "openai", "baseUrl": "https://endpoint.test/v1", "modelConfigId": "cfg1"})
        assert seen[0].headers["authorization"] == "Bearer stored-secret"

    run(scenario())


@pytest.mark.parametrize(
    "body",
    [
        {"apiType": "openai", "baseUrl": ""},
        {"apiType": "openai", "baseUrl": "file:///etc/passwd"},
        {"apiType": "openai", "baseUrl": "ftp://host/v1"},
        {"apiType": "openai", "baseUrl": "https://user:pass@host/v1"},
        {"apiType": "groq", "baseUrl": "https://host/v1"},
        "not an object",
    ],
)
def test_probe_rejects_unsafe_or_unsupported_requests(tmp_path, body):
    seen: list[httpx.Request] = []

    async def scenario():
        async with client_for(build_app(tmp_path, FakeServer(), probe_server(seen))) as http:
            response = await http.post("/api/v1/catalog/probe", json=body)
        assert response.status_code == 400
        assert seen == []  # nothing was fetched

    run(scenario())


@pytest.mark.parametrize(("status", "fragment"), [(401, "rejected the API key"), (500, "answered 500")])
def test_probe_reports_endpoint_failures_without_leaking_the_key(tmp_path, status, fragment):
    seen: list[httpx.Request] = []

    async def scenario():
        async with client_for(build_app(tmp_path, FakeServer(), probe_server(seen, status=status))) as http:
            response = await http.post("/api/v1/catalog/probe", json={
                "apiType": "openai", "baseUrl": "https://endpoint.test/v1", "apiKey": "sekret"})
        assert response.status_code == 502 and fragment in response.json()["error"]
        assert "sekret" not in response.text

    run(scenario())


def test_probe_rejects_an_oversized_model_list(tmp_path):
    big = {"data": [{"id": "m" * 100} for _ in range(30000)]}
    seen: list[httpx.Request] = []

    async def scenario():
        async with client_for(build_app(tmp_path, FakeServer(), probe_server(seen, payload=big))) as http:
            response = await http.post("/api/v1/catalog/probe", json={
                "apiType": "openai", "baseUrl": "https://endpoint.test/v1"})
        assert response.status_code == 502 and "too large" in response.json()["error"]

    run(scenario())


def test_the_models_endpoint_includes_catalogue_derived_modes(tmp_path):
    server = FakeServer()
    store = SimpleNamespace(
        resolve=make_store().resolve,
        list=lambda: _async([ModelConfigurationDto(id="g", provider="OpenAI", model="gpt-4.1", hasApiKey=True)]),
    )

    async def _list():
        return [ModelConfigurationDto(id="g", provider="OpenAI", model="gpt-4.1", hasApiKey=True)]

    store.list = _list
    app = create_app(
        Database(tmp_path / "t.db"), EngineAuthToken("tok"), model_configuration_store=store,
        capability_resolver=CapabilityResolver(catalogue=catalog_for(server)),
    )

    async def scenario():
        async with client_for(app) as http:
            models = (await http.get("/api/v1/models")).json()
        caps = next(m for m in models if m["id"] == "g")["capabilities"]
        assert caps["inputModes"] == ["text", "image", "document"] and "catalogue" in caps["sources"]

    run(scenario())


async def _async(value):
    return value
