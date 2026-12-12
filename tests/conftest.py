import pytest


@pytest.fixture(autouse=True)
def _no_real_engine_log_from_cli_tests(request, monkeypatch):
    """CLI tests call main() in-process; keep them from writing the user's real engine.log."""
    if request.module.__name__.endswith("test_logging_setup"):
        return
    monkeypatch.setattr("subconscious_engine.__main__.configure_engine_logging", lambda *a, **k: None)


@pytest.fixture(autouse=True)
def _tests_never_control_the_real_desktop(monkeypatch):
    """Engines built in tests must not grab this machine's screen, mouse or keyboard, or record audio."""
    monkeypatch.setenv("SUBCONSCIOUS_DESKTOP_CONTROL", "off")
    monkeypatch.setenv("SUBCONSCIOUS_MEETINGS", "off")
