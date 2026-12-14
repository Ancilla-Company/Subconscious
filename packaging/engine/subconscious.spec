# PyInstaller spec: builds one folder containing two executables that share
# the same runtime:
#   subconscious.exe       console build, for terminals / CLI use
#   subconscious-desktop.exe  windowed build, for shortcuts (no console flash)
#
# Run from the repository root:
#   python -m PyInstaller packaging/engine/subconscious.spec --noconfirm \
#       --distpath build/packaging/pyinstaller --workpath build/packaging/pyinstaller-work
from pathlib import Path

from PyInstaller.utils.hooks import collect_all, collect_submodules, copy_metadata

root = Path(SPECPATH).resolve().parents[1]
engine_src = root / "engine" / "src"
icon = str(engine_src / "subconscious_engine" / "app_icon.ico")

datas, binaries, hiddenimports = [], [], []
for package in (
    "subconscious_engine",  # graphs/*.json and app_icon.ico
    "pydantic_ai",
    "pydantic_graph",
    "keyring",
    "pystray",
):
    package_datas, package_binaries, package_hidden = collect_all(package)
    datas += package_datas
    binaries += package_binaries
    hiddenimports += package_hidden
# Hive (WebRTC) native modules: aiortc and its dependencies ship compiled
# extensions (av, pylibsrtp, cffi backends) that PyInstaller cannot discover.
for package in ("aiortc", "aioice", "av", "pylibsrtp", "OpenSSL", "cffi", "cryptography", "google_crc32c", "pyee", "dns"):
    try:
        package_datas, package_binaries, package_hidden = collect_all(package)
    except Exception:  # optional on platforms where a wheel is absent
        continue
    datas += package_datas
    binaries += package_binaries
    hiddenimports += package_hidden
hiddenimports += ["_cffi_backend", "subconscious_engine.hive.service"]
# On-device speech-to-text: sherpa-onnx is imported lazily and ships its own native
# libraries (onnxruntime, the recogniser), which PyInstaller cannot discover.
try:
    package_datas, package_binaries, package_hidden = collect_all("sherpa_onnx")
    datas += package_datas
    binaries += package_binaries
    hiddenimports += package_hidden + ["sherpa_onnx"]
except Exception:  # not installed: the engine reports local speech as unavailable
    pass
# The collect_all("subconscious_engine") above only finds data files when the engine is
# pip-installed; Analysis(pathex=...) is applied later, so a source-tree build gets none
# and the frozen app crashes on graphs/conscious.json. Bundle the package data straight
# from the source tree, mirroring [tool.setuptools.package-data] in engine/pyproject.toml.
engine_pkg = engine_src / "subconscious_engine"
for graph_file in sorted((engine_pkg / "graphs").glob("*.json")):
    datas.append((str(graph_file), "subconscious_engine/graphs"))
for locale_file in sorted((engine_pkg / "locales").glob("*.json")):
    datas.append((str(locale_file), "subconscious_engine/locales"))
assert any(Path(src).name == "en.template.json" for src, _ in datas), "locales/en.template.json missing"
for icon_file in sorted(engine_pkg.glob("*.ico")):
    datas.append((str(icon_file), "subconscious_engine"))
assert any(Path(src).name == "conscious.json" for src, _ in datas), "graphs/conscious.json missing"
# MCP client (configured tools: mcp.client.stdio / streamable_http). A previous production
# crash came from package data that was not bundled, so collect these packages in full
# rather than relying on import discovery.
for package in ("genai_prices", "logfire", "mcp", "anyio"):
    package_datas, package_binaries, package_hidden = collect_all(package)
    datas += package_datas
    binaries += package_binaries
    hiddenimports += package_hidden
# Many libraries read their own version via importlib.metadata at import time.
for distribution in ("pydantic-ai", "keyring", "uvicorn", "mcp"):
    datas += copy_metadata(distribution, recursive=True)
hiddenimports += collect_submodules("uvicorn")
# mcp.client.auth is the OAuth client (OAuthClientProvider) used by OAuth-protected remote tools;
# collect_all("mcp") already covers it, but it is listed explicitly so it can never be dropped.
hiddenimports += ["mcp.client.stdio", "mcp.client.streamable_http", "mcp.client.auth",
                  "mcp.client.auth.oauth2", "mcp.client.auth.utils", "mcp.shared.auth"]
hiddenimports += ["keyring.backends.Windows", "logging.handlers", "subconscious_engine.logging_setup", "pystray._win32", "tkinter"]

analysis = Analysis(
    [str(root / "packaging" / "engine" / "entry.py")],
    pathex=[str(engine_src)],
    datas=datas,
    binaries=binaries,
    hiddenimports=hiddenimports,
    excludes=["pytest", "selenium"],
)
pyz = PYZ(analysis.pure)

console_exe = EXE(
    pyz,
    analysis.scripts,
    [],
    exclude_binaries=True,
    name="subconscious",
    console=True,
    icon=icon,
)
tray_exe = EXE(
    pyz,
    analysis.scripts,
    [],
    exclude_binaries=True,
    name="subconscious-desktop",
    console=False,
    icon=icon,
)
COLLECT(
    console_exe,
    tray_exe,
    analysis.binaries,
    analysis.datas,
    name="engine",
)
