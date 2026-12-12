"""Desktop status indicator for the background engine process."""

from collections.abc import Callable
from importlib.resources import files
import shlex
import subprocess
import sys
from threading import RLock
from typing import Protocol
import warnings
import webbrowser

from . import __version__
from .client_identity import ClientInfo, client_menu_labels
from .desktop_launcher import launch_desktop_app

LaunchAction = Callable[[str, str], None]

PROJECT_URL = "https://subconscious.chat/"
DOCUMENTATION_URL = "https://github.com/Ancilla-Company/Subconscious#readme"
LICENSE_URL = "https://github.com/Ancilla-Company/Subconscious/blob/main/LICENSE"
ISSUES_URL = "https://github.com/Ancilla-Company/Subconscious/issues"


class BackgroundStatusIndicator(Protocol):
    def start(self, on_quit: Callable[[], None], token: str) -> None: ...

    def set_clients(self, clients: tuple[ClientInfo, ...]) -> None: ...

    def notify(self, message: str, *, title: str | None = None) -> None: ...

    def set_control_stop(self, stop: Callable[[], None] | None) -> None: ...

    def set_meeting_action(self, label: str | None, action: Callable[[], None] | None,
                           enabled: bool = True) -> None: ...

    def set_meeting_controls(self, show: Callable[[], None] | None) -> None: ...

    def stop(self) -> None: ...


def build_join_command(address: str, token: str) -> str:
    """Build a shell command that launches the desktop client for this engine."""
    arguments = [
        "subconscious",
        "desktop",
        "--engine-url",
        address,
        "--token",
        token,
    ]
    if sys.platform == "win32":
        return subprocess.list2cmdline(arguments)
    return shlex.join(arguments)


def _copy_to_clipboard(text: str) -> None:
    import tkinter

    root = tkinter.Tk()
    try:
        root.withdraw()
        root.clipboard_clear()
        root.clipboard_append(text)
        root.update()
    finally:
        root.destroy()


def _desktop_stub(_address: str, _token: str) -> None:
    warnings.warn("Desktop UI launch support is not implemented yet.", RuntimeWarning)


def _browser_stub(_address: str, _token: str) -> None:
    warnings.warn("Browser launch support is not implemented yet.", RuntimeWarning)


def _web_ui_stub(_address: str, _token: str) -> None:
    warnings.warn("Web UI launch support is not implemented yet.", RuntimeWarning)


def _icon_image():
    from PIL import Image

    icon_resource = files("subconscious_engine").joinpath("app_icon.ico")
    with icon_resource.open("rb") as icon_stream:
        image = Image.open(icon_stream)
        image.load()
    return image


class SystemTrayStatusIndicator:
    """Shows engine status and client actions in the system tray."""

    def __init__(
        self,
        address: str,
        *,
        local_address: str | None = None,
        lan_enabled: bool = False,
        dev: bool = False,
        copy_text: Callable[[str], None] | None = None,
        open_desktop: LaunchAction | None = None,
        open_browser: LaunchAction | None = None,
        open_web_ui: LaunchAction | None = None,
        open_url: Callable[[str], object] | None = None,
    ) -> None:
        self.address = address
        self.local_address = local_address or address
        self.lan_enabled = lan_enabled
        self.dev = dev
        self._copy_text = copy_text or _copy_to_clipboard
        self._open_desktop = open_desktop or launch_desktop_app
        self._open_browser = open_browser or _browser_stub
        self._open_web_ui = open_web_ui or _web_ui_stub
        self._open_url = open_url or webbrowser.open
        self._clients: tuple[ClientInfo, ...] = ()
        self._lock = RLock()
        self._icon = None
        self._stop_control: Callable[[], None] | None = None
        self._meeting_label: str | None = None
        self._meeting_action: Callable[[], None] | None = None
        self._meeting_enabled = False
        self._meeting_controls: Callable[[], None] | None = None

    def set_meeting_controls(self, show: Callable[[], None] | None) -> None:
        """"Show meeting note taker controls": shown only while notes are being taken."""
        with self._lock:
            self._meeting_controls = show
            icon = self._icon
        if icon is not None:
            try:
                icon.update_menu()
            except Exception as error:
                warnings.warn(f"The tray menu could not be updated: {error}", RuntimeWarning)

    def set_meeting_action(self, label: str | None, action: Callable[[], None] | None,
                           enabled: bool = True) -> None:
        """The meeting note taker's tray item: its text, what it does, and whether it can be clicked.

        A greyed out item (``enabled`` false) says in its text why it cannot be used.
        """
        with self._lock:
            self._meeting_label, self._meeting_action = label, action
            self._meeting_enabled = enabled and action is not None
            icon = self._icon
        if icon is not None:
            try:
                icon.update_menu()
            except Exception as error:
                warnings.warn(f"The tray menu could not be updated: {error}", RuntimeWarning)

    def set_control_stop(self, stop: Callable[[], None] | None) -> None:
        """Show (or hide) "Stop AI control" in the tray menu while something drives this computer."""
        with self._lock:
            self._stop_control = stop
            icon = self._icon
        if icon is not None:
            try:
                icon.update_menu()
            except Exception as error:
                warnings.warn(f"The tray menu could not be updated: {error}", RuntimeWarning)

    def start(self, on_quit: Callable[[], None], token: str) -> None:
        try:
            import pystray

            def tray_action(label: str, action: Callable[[], None]):
                def invoke(_icon, _item) -> None:
                    try:
                        action()
                    except Exception as error:
                        warnings.warn(
                            f"Tray action '{label}' failed: {error}", RuntimeWarning
                        )

                return invoke

            def quit_engine(icon, _item) -> None:
                on_quit()
                icon.stop()
                with self._lock:
                    if self._icon is icon:
                        self._icon = None

            def connected_clients():
                with self._lock:
                    clients = self._clients
                return tuple(
                    pystray.MenuItem(label, None, enabled=False)
                    for label in client_menu_labels(clients)
                )
            def link_item(label: str, url: str):
                return pystray.MenuItem(
                    label,
                    tray_action(label, lambda: self._open_url(url)),
                )

            join_command = build_join_command(self.address, token)
            clients_menu = pystray.Menu(connected_clients)
            open_menu = pystray.Menu(
                pystray.MenuItem(
                    "Desktop",
                    tray_action(
                        "Open Desktop",
                        lambda: self._open_desktop(self.address, token),
                    ),
                ),
                pystray.MenuItem(
                    "Browser",
                    tray_action(
                        "Open Browser",
                        lambda: self._open_browser(self.address, token),
                    ),
                ),
                pystray.MenuItem(
                    "Web",
                    tray_action(
                        "Open Web UI",
                        lambda: self._open_web_ui(self.address, token),
                    ),
                ),
            )
            help_menu = pystray.Menu(
                link_item("Subconscious.chat", PROJECT_URL),
                link_item("Documentation", DOCUMENTATION_URL),
                link_item("Report an Issue", ISSUES_URL),
            )
            about_menu = pystray.Menu(
                pystray.MenuItem("Subconscious", None, enabled=False),
                pystray.MenuItem(
                    "Distributed agentic AI for every device",
                    None,
                    enabled=False,
                ),
                pystray.MenuItem(
                    f"Engine version: {__version__}",
                    None,
                    enabled=False,
                ),
                pystray.MenuItem("© 2026 Subconscious", None, enabled=False),
                pystray.Menu.SEPARATOR,
                link_item("View License", LICENSE_URL),
            )
            lan_status = (
                (
                    pystray.MenuItem(
                        f"LAN: {self.address}", None, enabled=False
                    ),
                )
                if self.lan_enabled
                else ()
            )
            menu = pystray.Menu(
                pystray.MenuItem(
                    f"Subconscious\t{__version__}", None, enabled=False
                ),
                pystray.Menu.SEPARATOR,
                *lan_status,
                pystray.MenuItem(
                    f"Local: {self.local_address}", None, enabled=False
                ),
                pystray.MenuItem(
                    f"Mode: {'Dev' if self.dev else 'Live'}",
                    None,
                    enabled=False,
                ),
                pystray.Menu.SEPARATOR,
                pystray.MenuItem(
                    "Copy Join Command",
                    tray_action(
                        "Copy Join Command",
                        lambda: self._copy_text(join_command),
                    ),
                ),
                pystray.MenuItem(
                    "Stop AI control of this computer",
                    tray_action("Stop AI control", lambda: self._stop_control and self._stop_control()),
                    visible=lambda _item: self._stop_control is not None,
                ),
                pystray.MenuItem(
                    lambda _item: self._meeting_label or "Meeting note taker",
                    tray_action("Meeting note taker", lambda: self._meeting_action and self._meeting_action()),
                    enabled=lambda _item: self._meeting_enabled,
                    visible=lambda _item: self._meeting_label is not None,
                ),
                pystray.MenuItem(
                    "Show meeting note taker controls",
                    tray_action("Show meeting note taker controls",
                                lambda: self._meeting_controls and self._meeting_controls()),
                    visible=lambda _item: self._meeting_controls is not None,
                ),
                pystray.MenuItem("Connected Clients", clients_menu),
                pystray.Menu.SEPARATOR,
                pystray.MenuItem("Open", open_menu),
                pystray.MenuItem("Help", help_menu),
                pystray.MenuItem("About", about_menu),
                pystray.Menu.SEPARATOR,
                pystray.MenuItem(
                    "Open Desktop",
                    tray_action(
                        "Open Desktop",
                        lambda: self._open_desktop(self.address, token),
                    ),
                    default=True,
                    visible=False,
                ),
                pystray.MenuItem("Quit", quit_engine),
            )
            icon = pystray.Icon(
                "subconscious-engine", _icon_image(), "Subconscious Engine", menu
            )
            with self._lock:
                self._icon = icon
            icon.run_detached()
        except Exception as error:
            with self._lock:
                self._icon = None
            warnings.warn(f"System tray icon could not be started: {error}", RuntimeWarning)

    def set_clients(self, clients: tuple[ClientInfo, ...]) -> None:
        normalized = tuple(clients)
        with self._lock:
            if normalized == self._clients:
                return
            self._clients = normalized
            icon = self._icon
        if icon is not None:
            try:
                icon.update_menu()
            except Exception as error:
                warnings.warn(
                    f"Connected-client tray menu could not be updated: {error}",
                    RuntimeWarning,
                )

    def notify(self, message: str, *, title: str | None = None) -> None:
        """Show a desktop notification balloon from the tray icon.

        A no-op when there is no icon, and never raises: some pystray backends
        (notably certain Linux trays) do not implement notifications, so a
        failure here must not disturb the turn that triggered it.
        """
        with self._lock:
            icon = self._icon
        if icon is None:
            return
        try:
            icon.notify(message, title or "Subconscious")
        except Exception as error:
            warnings.warn(
                f"Tray notification could not be shown: {error}", RuntimeWarning
            )

    def stop(self) -> None:
        with self._lock:
            icon = self._icon
            self._icon = None
        if icon is not None:
            try:
                icon.remove_notification()
            except Exception:
                pass
            icon.stop()
