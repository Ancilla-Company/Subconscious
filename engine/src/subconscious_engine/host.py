"""Composition root and Uvicorn lifecycle for the engine."""

import asyncio
from collections.abc import Callable
import errno
from typing import TYPE_CHECKING, Any
import ipaddress
import logging
import os
import socket
import sys
from urllib.parse import urlsplit

import uvicorn

from . import __version__
from .account import AccountServerClient, AccountSessionService
from .agents import AgentManager
from .api import create_app
from .auth import EngineAuthToken
from .capabilities import CapabilityResolver, RemoteCapabilitySource
from .catalog import CatalogClient
from .background import BackgroundStatusIndicator, SystemTrayStatusIndicator
from .desktop import build_desktop_service
from .desktop.notifier import SessionNotifier
from .meetings import MeetingService, MeetingSettings
from .meetings.tools import MeetingTools
from .desktop.dictation_shortcut import DictationShortcut
from .config import EngineConfig, Environment
from .configuration import EncryptedModelConfigurationStore
from .events import EventBus
from .graph_engine import GraphEngine
from .graphs import GraphKind, load_graph_schema
from .hive.service import HiveService
from .subconscious_loop import SubconsciousWorker
from .telemetry import TelemetryStore
from .tool_registry import PortableToolRegistry, ToolRegistryConfig
from .tools.subconscious_tools import SubconsciousToolset
from .runtime import RuntimeInfo, RuntimeInfoWriter
from .services.rag_service import WorkspaceRagService
from .storage import Database
from .tools import ToolRegistry
from .logging_setup import logged_suppress, spawn_logged

from .profiles import DEFAULT_PROFILE_ID

if TYPE_CHECKING:
    from .profiles import Profile, ProfileManager

StatusIndicatorFactory = Callable[..., BackgroundStatusIndicator]

logger = logging.getLogger(__name__)

# EADDRINUSE on POSIX plus the Windows WSAEADDRINUSE code.
_ADDRESS_IN_USE_ERRORS = {errno.EADDRINUSE, 10048}
# Windows WSAEACCES: port is in a reserved range (or exclusively held).
_ADDRESS_BLOCKED_ERRORS = {errno.EACCES, 10013}


class EngineAlreadyRunningError(OSError):
    """Raised when the engine port is already bound by another process."""

    def __init__(self, port: int) -> None:
        super().__init__(f"Another Subconscious engine is already running on port {port}.")
        self.port = port


class EngineHost:
    DEVELOPMENT_PORT = 51515
    PRODUCTION_PORT = 51516
    DEMO_PORT = 51513
    DEVELOPMENT_TOKEN = "subconscious-dev-token"
    DEMO_TOKEN = "subconscious-demo-token"

    def __init__(
        self,
        config: EngineConfig,
        status_indicator_factory: StatusIndicatorFactory = SystemTrayStatusIndicator,
        *,
        profiles: "ProfileManager | None" = None,
        profile: "Profile | None" = None,
    ) -> None:
        self.config = config
        self.profiles = profiles
        self.profile_id = profile.id if profile is not None else (config.profile_id or DEFAULT_PROFILE_ID)
        self.token = self._stable_token(config) or EngineAuthToken.generate()
        self.database = Database(config.resolved_data_directory / "subconscious.db")
        self.model_configuration_store = EncryptedModelConfigurationStore(
            config.resolved_data_directory
        )
        self.event_bus = EventBus()
        # Desktop control exists only on a machine that can really be controlled (an interactive
        # desktop with the platform libraries); otherwise no tool is registered for it.
        self.desktop_notifier = SessionNotifier()
        self.desktop = build_desktop_service(self.desktop_notifier)
        self.tool_registry = ToolRegistry(desktop=self.desktop)
        self.rag_service = WorkspaceRagService()
        self.agent_manager = AgentManager()
        self.telemetry = TelemetryStore(config.resolved_data_directory / "telemetry.db")
        registry_config, self.tool_registry_config_path = ToolRegistryConfig.load(
            config.resolved_data_directory
        )
        self.portable_tool_registry = PortableToolRegistry(registry_config)
        foreground_schema = load_graph_schema(
            GraphKind.FOREGROUND, config.resolved_conscious_graph
        )
        subconscious_schema = load_graph_schema(
            GraphKind.SUBCONSCIOUS, config.resolved_subconscious_graph
        )
        subconscious_toolset = SubconsciousToolset(
            config.resolved_data_directory, self.telemetry
        )

        async def subconscious_model():
            identifier = config.subconscious_model_id or os.getenv(
                "SUBCONSCIOUS_REFLECTION_MODEL"
            )
            if identifier:
                return await self.model_configuration_store.resolve(identifier)
            configured = await self.model_configuration_store.list()
            return (
                await self.model_configuration_store.resolve(configured[0].id)
                if configured
                else None
            )

        self.graph_engine = GraphEngine(
            self.telemetry,
            self.portable_tool_registry,
            foreground_schema,
            subconscious_schema,
            self.agent_manager,
            subconscious_model,
            subconscious_toolset.tools(),
            config.resolved_data_directory / "context",
        )
        self.subconscious_worker = (
            SubconsciousWorker(
                self.graph_engine,
                config.reflection_interval_seconds,
            )
            if config.subconscious_enabled
            else None
        )
        capabilities_url = config.capabilities_url or os.getenv("SUBCONSCIOUS_CAPABILITIES_URL")
        logger.info(
            "account server: %s",
            urlsplit(config.resolved_account_server_url).netloc,
        )
        self.account_session_service = AccountSessionService(
            AccountServerClient(config.resolved_account_server_url),
            credential_store=self.model_configuration_store,
            keyring_namespace=config.profile_id,
        )
        # The model catalogue lives on the same server as accounts. It feeds the model
        # picker and each model's input modes; an unreachable server only costs the
        # catalogue layer, chat and the heuristics keep working.
        self.catalog_client = CatalogClient(
            config.resolved_account_server_url,
            cache_file=config.resolved_data_directory / "catalog-cache.json",
        )
        self.app = create_app(
            self.database,
            self.token,
            self.model_configuration_store,
            self.event_bus,
            self.tool_registry,
            self.rag_service,
            self.agent_manager,
            self.graph_engine,
            self.subconscious_worker,
            self.account_session_service,
            remote_tools_config=config.hive.remote_tools,
            capability_resolver=CapabilityResolver(
                RemoteCapabilitySource(
                    capabilities_url,
                    token=config.capabilities_token
                    or os.getenv("SUBCONSCIOUS_CAPABILITIES_TOKEN"),
                )
                if capabilities_url
                else None,
                catalogue=self.catalog_client,
            ),
            dev_models=config.dev,
            catalog_client=self.catalog_client,
        )
        hive = config.hive
        self.hive_service = HiveService(
            account=self.account_session_service,
            credential_store=self.model_configuration_store,
            data_directory=config.resolved_data_directory,
            keyring_namespace=config.profile_id,
            enabled=hive.enabled,
            server_url=hive.server_url,
            stun_servers=hive.stun_servers,
            node_name=hive.node_name,
            app_version=__version__,
            direct_timeout=hive.direct_timeout_seconds,
            relay_enabled=hive.relay_enabled,
            force_relay=hive.force_relay,
            auto_approve_account_devices=hive.auto_approve_account_devices,
        )
        self.app.state.hive_service = self.hive_service
        self.app.state.desktop = self.desktop
        # Connection discovery searches the registries the user configured (official + GitHub by default).
        self.app.state.portable_tool_registry = self.portable_tool_registry
        self.desktop_notifier.attach(self.app)
        # Meeting detection and live transcription run for as long as this engine does.
        self.meetings = MeetingService(
            self.app, settings=MeetingSettings.load(config.resolved_data_directory),
            directory=config.resolved_data_directory)
        self.app.state.meetings = self.meetings
        self.app.state.meeting_tools = MeetingTools(self.meetings)
        # The system-wide dictation shortcut (off until the user turns it on in Settings, Audio).
        self.dictation_shortcut = DictationShortcut(self.app, config.resolved_data_directory)
        self.app.state.dictation_shortcut = self.dictation_shortcut
        self.app.state.profile_manager = profiles
        self.app.state.profile_id = self.profile_id
        self.hive_service.attach(self.app)
        self._status_indicator_factory = status_indicator_factory
        self._status_indicator: BackgroundStatusIndicator | None = None
        self._server: uvicorn.Server | None = None
        self._listener: socket.socket | None = None
        self._loop: asyncio.AbstractEventLoop | None = None
        self._ready = asyncio.Event()
        self._stop_requested = False
        self._bound_port: int | None = None

    @property
    def bind_host(self) -> str:
        return "0.0.0.0" if self.config.lan_enabled else "127.0.0.1"

    @classmethod
    def _stable_token(cls, config: EngineConfig) -> "EngineAuthToken | None":
        """The fixed token for an environment, or None to generate one.

        The development and demo environments use stable tokens so clients can
        connect without copying a join command. Secondary profiles always get a
        generated token.
        """
        if config.profile_id is not None:
            return None
        if config.environment is Environment.demo:
            return EngineAuthToken(cls.DEMO_TOKEN)
        if config.environment is Environment.development:
            return EngineAuthToken(cls.DEVELOPMENT_TOKEN)
        return None

    @classmethod
    def default_port_for(cls, environment: Environment) -> int:
        return {
            Environment.production: cls.PRODUCTION_PORT,
            Environment.development: cls.DEVELOPMENT_PORT,
            Environment.demo: cls.DEMO_PORT,
        }[environment]

    @property
    def requested_port(self) -> int:
        if self.config.port is not None:
            return self.config.port
        return self.default_port_for(self.config.environment)

    @property
    def bound_port(self) -> int:
        if self._bound_port is None:
            raise RuntimeError("The engine has not bound a port yet.")
        return self._bound_port

    @property
    def is_ready(self) -> bool:
        return self._ready.is_set()

    @property
    def address(self) -> str:
        host = self._lan_address() if self.config.lan_enabled else "127.0.0.1"
        return f"http://{host}:{self.bound_port}/api/v1/"

    @property
    def local_address(self) -> str:
        return f"http://localhost:{self.bound_port}/api/v1/"

    async def wait_until_ready(self, timeout: float = 10.0) -> None:
        await asyncio.wait_for(self._ready.wait(), timeout)

    def set_tray_clients(self, clients: tuple[Any, ...]) -> None:
        """Show these clients in the tray menu (no-op when there is no tray)."""
        indicator = self._status_indicator
        if indicator is not None:
            indicator.set_clients(clients)

    def request_quit(self) -> None:
        """The tray's Quit: tell this machine's clients to close, then stop.

        Clients on this machine (the desktop app) are tied to the engine the
        user just quit, so they are asked to close with it. Safe to call from a
        tray callback thread.
        """
        loop = self._loop
        if loop is None or not loop.is_running():
            self.request_stop()
            return
        asyncio.run_coroutine_threadsafe(self._announce_quit_then_stop(), loop)

    async def _announce_quit_then_stop(self) -> None:
        try:
            registry = self.app.state.client_registry
            with logged_suppress(Exception):
                await asyncio.wait_for(
                    registry.broadcast_local("engine.shutdown", {"reason": "quit"}),
                    timeout=1.0,
                )
            # Give clients a moment to store unsaved text through this engine.
            await asyncio.sleep(1.0)
        finally:
            self.request_stop()

    def request_stop(self) -> None:
        """Request graceful shutdown; safe to call from a tray callback thread."""
        self._stop_requested = True
        loop = self._loop
        if loop is not None and loop.is_running():
            loop.call_soon_threadsafe(self._signal_stop)
        else:
            self._signal_stop()

    def _signal_stop(self) -> None:
        if self._server is not None:
            self._server.should_exit = True

    def _port_has_listener(self, port: int) -> bool:
        probe_host = "127.0.0.1" if self.bind_host in ("0.0.0.0", "") else self.bind_host
        try:
            with socket.create_connection((probe_host, port), timeout=0.5):
                return True
        except OSError as error:
            logger.debug("No listener on port %s: %s", port, error)
            return False

    async def serve(self) -> None:
        if self._listener is not None or self._server is not None:
            raise RuntimeError("The engine host is already running.")

        self._loop = asyncio.get_running_loop()
        self.desktop_notifier.bind_loop(self._loop)
        self.meetings.start_watching()
        self.dictation_shortcut.start()
        listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        server_task: asyncio.Task[None] | None = None
        unsubscribe_clients: Callable[[], None] | None = None
        runtime_written = False
        try:
            if sys.platform == "win32":
                # SO_REUSEADDR lets two engines share a port on Windows.
                listener.setsockopt(socket.SOL_SOCKET, socket.SO_EXCLUSIVEADDRUSE, 1)
            else:
                listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            try:
                listener.bind((self.bind_host, self.requested_port))
            except OSError as error:
                codes = {error.errno, getattr(error, "winerror", None)}
                if codes & _ADDRESS_IN_USE_ERRORS:
                    raise EngineAlreadyRunningError(self.requested_port) from error
                if self.requested_port and codes & _ADDRESS_BLOCKED_ERRORS:
                    # Windows refuses binds inside reserved port ranges (Hyper-V,
                    # WSL, Docker) with WSAEACCES. With SO_EXCLUSIVEADDRUSE the same
                    # code can mean a live listener, so probe before falling back.
                    if self._port_has_listener(self.requested_port):
                        raise EngineAlreadyRunningError(self.requested_port) from error
                    logger.warning(
                        "Port %s is blocked or reserved by the OS (%s); falling back to an available port.",
                        self.requested_port,
                        error,
                    )
                    listener.close()
                    listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
                    if sys.platform == "win32":
                        listener.setsockopt(socket.SOL_SOCKET, socket.SO_EXCLUSIVEADDRUSE, 1)
                    listener.bind((self.bind_host, 0))
                    logger.warning("Engine fell back to port %s.", listener.getsockname()[1])
                else:
                    raise
            listener.listen(2048)
            self._listener = listener
            self._bound_port = int(listener.getsockname()[1])
            # The OAuth sign-in for remote tools redirects the browser back to this port.
            self.app.state.oauth_broker.set_port(self._bound_port)

            server = uvicorn.Server(
                uvicorn.Config(
                    self.app,
                    log_level="debug" if self.config.dev else "info",
                    # Leave logger wiring to logging_setup so uvicorn lands in engine.log.
                    log_config=None,
                )
            )
            self._server = server
            if self._stop_requested:
                server.should_exit = True
            server_task = spawn_logged(server.serve(sockets=[listener]))
            await self._wait_for_start(server, server_task)

            runtime = RuntimeInfo(
                host="127.0.0.1",
                port=self.bound_port,
                token=self.token.value,
                pid=os.getpid(),
                version=__version__,
                node_id=self.config.node_id,
            )
            RuntimeInfoWriter.write(self.config.resolved_data_directory, runtime)
            runtime_written = True
            if self.config.lan_enabled:
                logger.info("LAN joining token: %s", self.token.value)
            if not self.config.headless:
                self._status_indicator = self._status_indicator_factory(
                    self.address,
                    local_address=self.local_address,
                    lan_enabled=self.config.lan_enabled,
                    dev=self.config.dev,
                )
                # With profiles, the manager feeds the tray the clients of every instance.
                if self.profiles is None:
                    unsubscribe_clients = self.app.state.client_registry.subscribe(
                        self._status_indicator.set_clients
                    )
                self._status_indicator.start(self.request_quit, self.token.value)
                if self.profiles is not None:
                    self.profiles.push_clients()
                # Let the turn/agent-run code raise desktop notifications without
                # knowing about the tray. A no-op when headless.
                indicator = self._status_indicator
                self.desktop_notifier.tray = indicator
                self.meetings.tray = indicator
                self.app.state.notify_desktop = (
                    lambda message, title=None: indicator.notify(message, title=title)
                )
            self._ready.set()
            # Resume an existing account session and start the hive only if the
            # user is signed in; failures never block the local engine.
            hive_startup = spawn_logged(self.hive_service.startup())
            try:
                await server_task
            finally:
                hive_startup.cancel()
                with logged_suppress(asyncio.CancelledError, Exception):
                    await hive_startup
        finally:
            with logged_suppress(Exception):
                await self.meetings.shutdown()
            self.dictation_shortcut.stop()
            if self.desktop is not None:
                self.desktop.sessions.stop("the engine is shutting down")
                self.desktop.close()
            with logged_suppress(Exception):
                await self.hive_service.shutdown()
            self._signal_stop()
            if server_task is not None and not server_task.done():
                with logged_suppress(asyncio.CancelledError):
                    await server_task
            if unsubscribe_clients is not None:
                unsubscribe_clients()
            if self._status_indicator is not None:
                self._status_indicator.stop()
                self._status_indicator = None
            if runtime_written:
                RuntimeInfoWriter.delete(
                    self.config.resolved_data_directory, expected_pid=os.getpid()
                )
            listener.close()
            self._ready.clear()
            self._listener = None
            self._server = None
            self._loop = None

    @staticmethod
    async def _wait_for_start(
        server: uvicorn.Server, server_task: asyncio.Task[None]
    ) -> None:
        while not server.started:
            if server_task.done():
                await server_task
                raise RuntimeError("The engine server stopped before becoming ready.")
            await asyncio.sleep(0.01)

    @staticmethod
    def _lan_address() -> str:
        candidates: set[str] = set()
        with logged_suppress(OSError):
            candidates.update(
                info[4][0]
                for info in socket.getaddrinfo(
                    socket.gethostname(), None, socket.AF_INET, socket.SOCK_STREAM
                )
            )
        for candidate in sorted(candidates):
            address = ipaddress.ip_address(candidate)
            if not (
                address.is_loopback or address.is_link_local or address.is_unspecified
            ):
                return candidate
        return "127.0.0.1"
