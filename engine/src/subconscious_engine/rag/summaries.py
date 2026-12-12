"""Deterministic, model-free file summaries and keywords for the search catalog.

Summaries are structural and extractive (symbols, headings, keys), not semantic. They are
produced only from content the indexer was already permitted to read; sensitive files never
reach this module. Every parser is bounded and any failure falls back to a generic summary.
"""

from __future__ import annotations

import ast
import json
import logging
import re
import tomllib
from collections import Counter
from pathlib import PurePosixPath

_LOG = logging.getLogger(__name__)
SUMMARY_VERSION = 1
_MAX_SUMMARY = 1200
_MAX_KEYWORDS = 40
_MAX_PARSE_CHARS = 400_000

_LANGUAGES = {
    ".py": "python", ".pyi": "python", ".js": "javascript", ".jsx": "javascript",
    ".mjs": "javascript", ".ts": "typescript", ".tsx": "typescript", ".dart": "dart",
    ".go": "go", ".rs": "rust", ".java": "java", ".kt": "kotlin", ".cs": "csharp",
    ".c": "c", ".h": "c", ".cpp": "cpp", ".hpp": "cpp", ".rb": "ruby", ".php": "php",
    ".swift": "swift", ".sh": "shell", ".ps1": "powershell", ".sql": "sql",
    ".html": "html", ".css": "css", ".md": "markdown", ".markdown": "markdown",
    ".rst": "rst", ".txt": "text", ".json": "json", ".toml": "toml", ".yaml": "yaml",
    ".yml": "yaml", ".xml": "xml", ".csv": "csv", ".ini": "ini", ".cfg": "ini",
}
_DOC_EXTENSIONS = {".md", ".markdown", ".rst", ".txt"}
_CONFIG_EXTENSIONS = {".json", ".toml", ".yaml", ".yml", ".ini", ".cfg", ".xml"}
_STOPWORDS = frozenset(
    "a an and are as at be by for from has have in is it its of on or that the this to was "
    "were will with not but if else then self cls none true false return def class import "
    "var let const function new int str string void public private static final".split()
)
_CAMEL = re.compile(r"[A-Z]+(?=[A-Z][a-z])|[A-Z]?[a-z]+|[A-Z]+|\d+")
_WORD = re.compile(r"[A-Za-z_][A-Za-z0-9_]{2,}")
_HEADING = re.compile(r"^(#{1,4})\s+(.+?)\s*#*\s*$")
_SYMBOL = re.compile(
    r"^\s*(?:export\s+)?(?:default\s+)?(?:abstract\s+)?(?:async\s+)?"
    r"(?:class|interface|enum|type|function|func|fn|def|struct|trait)\s+([A-Za-z_][A-Za-z0-9_]*)",
    re.MULTILINE,
)


def language_for(path: str) -> str | None:
    name = PurePosixPath(path).name.casefold()
    if name in {"dockerfile", "makefile"}:
        return name
    return _LANGUAGES.get(PurePosixPath(path).suffix.casefold())


def kind_for(path: str) -> str:
    """Coarse category from the path alone (cheap enough for discovery)."""
    pure = PurePosixPath(path.casefold())
    name, suffix = pure.name, pure.suffix
    parts = set(pure.parts[:-1])
    if name.startswith("test_") or name.endswith(("_test.py", ".test.ts", ".spec.ts", "_test.go")) \
            or parts & {"test", "tests", "__tests__", "spec"}:
        return "test"
    if name.startswith("readme") or suffix in _DOC_EXTENSIONS or parts & {"docs", "doc"}:
        return "documentation"
    if suffix in _CONFIG_EXTENSIONS or name in {"dockerfile", "makefile", ".gitignore"}:
        return "configuration"
    if suffix in {".png", ".jpg", ".jpeg", ".gif", ".svg", ".ico", ".webp", ".mp3", ".mp4",
                  ".wav", ".ttf", ".woff", ".woff2", ".pdf"}:
        return "asset"
    if suffix in _LANGUAGES:
        return "source"
    return "unknown"


def split_identifier(value: str) -> list[str]:
    """``WorkspaceRagService`` / ``rag_service`` / ``rag-service.py`` -> lowercase words."""
    words: list[str] = []
    for piece in re.split(r"[^A-Za-z0-9]+", value):
        words.extend(match.group(0).casefold() for match in _CAMEL.finditer(piece))
    return words


def path_terms(path: str) -> str:
    """Searchable words derived from a path (used before any content is read)."""
    return " ".join(dict.fromkeys(split_identifier(path)))


def _keywords(texts: list[str], extra: list[str] | None = None) -> str:
    counts: Counter[str] = Counter()
    for text in texts:
        for token in _WORD.findall(text):
            for word in split_identifier(token):
                if len(word) > 2 and word not in _STOPWORDS and not word.isdigit():
                    counts[word] += 1
    ordered = [word for word, _ in counts.most_common(_MAX_KEYWORDS)]
    for word in extra or []:
        if word not in ordered:
            ordered.append(word)
    return " ".join(ordered[:_MAX_KEYWORDS])


def _clip(text: str, limit: int = _MAX_SUMMARY) -> str:
    text = re.sub(r"[ \t]+", " ", text).strip()
    return text if len(text) <= limit else text[: limit - 1].rstrip() + "…"


def _python(text: str) -> tuple[list[str], list[str], list[str]]:
    tree = ast.parse(text)
    lines: list[str] = []
    names: list[str] = []
    doc = ast.get_docstring(tree)
    if doc:
        lines.append(doc.strip().splitlines()[0])
    imports: list[str] = []
    classes: list[str] = []
    functions: list[str] = []
    exported: list[str] = []
    for node in tree.body:
        if isinstance(node, ast.Import):
            imports.extend(alias.name.split(".")[0] for alias in node.names)
        elif isinstance(node, ast.ImportFrom) and node.module:
            imports.append(node.module.split(".")[0])
        elif isinstance(node, ast.ClassDef):
            classes.append(node.name)
        elif isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            functions.append(node.name)
        elif isinstance(node, ast.Assign) and any(
                isinstance(t, ast.Name) and t.id == "__all__" for t in node.targets):
            if isinstance(node.value, (ast.List, ast.Tuple)):
                exported = [e.value for e in node.value.elts
                            if isinstance(e, ast.Constant) and isinstance(e.value, str)]
    if exported:
        lines.append("Exports: " + ", ".join(exported[:20]))
    if classes:
        lines.append("Classes: " + ", ".join(classes[:20]))
    public = [name for name in functions if not name.startswith("_")]
    if public:
        lines.append("Functions: " + ", ".join(public[:20]))
    unique_imports = list(dict.fromkeys(imports))
    if unique_imports:
        lines.append("Imports: " + ", ".join(unique_imports[:15]))
    names = classes + functions + exported
    return lines, names, unique_imports


def _markdown(text: str) -> tuple[list[str], list[str]]:
    headings: list[str] = []
    first_paragraph = ""
    for raw in text.splitlines():
        match = _HEADING.match(raw)
        if match:
            headings.append(match.group(2).strip())
        elif not first_paragraph and raw.strip() and not raw.startswith(("```", "---", "|")):
            first_paragraph = raw.strip()
    lines = []
    if headings:
        lines.append("Headings: " + "; ".join(headings[:15]))
    if first_paragraph:
        lines.append(first_paragraph)
    return lines, headings


def _keys(value: object, depth: int = 0) -> list[str]:
    """Top-level (and one nested level of) mapping keys only; values are never emitted."""
    if not isinstance(value, dict):
        return []
    found: list[str] = []
    for key, child in list(value.items())[:40]:
        found.append(str(key))
        if depth == 0 and isinstance(child, dict):
            found.extend(f"{key}.{sub}" for sub in list(child)[:8])
    return found


def _structured(extension: str, text: str) -> list[str]:
    value: object
    if extension == ".json":
        value = json.loads(text)
    elif extension == ".toml":
        value = tomllib.loads(text)
    else:
        import yaml  # PyYAML is already an engine dependency

        value = yaml.safe_load(text)
    keys = _keys(value)
    if not keys and isinstance(value, list):
        return [f"List of {len(value)} items"]
    return ["Keys: " + ", ".join(keys[:30])] if keys else []


def _generic(text: str) -> list[str]:
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    return [" ".join(lines[:3])] if lines else []


def summarize(rel_path: str, text: str) -> tuple[str, str]:
    """Return ``(structural_summary, keywords)`` for permitted, already-read text."""
    path = PurePosixPath(rel_path)
    extension = path.suffix.casefold()
    language = language_for(rel_path)
    kind = kind_for(rel_path)
    sample = text[:_MAX_PARSE_CHARS]
    lines: list[str] = []
    symbols: list[str] = []
    try:
        if extension in {".py", ".pyi"}:
            lines, symbols, _ = _python(sample)
        elif extension in {".md", ".markdown", ".rst"}:
            lines, symbols = _markdown(sample)
        elif extension in {".json", ".toml", ".yaml", ".yml"}:
            lines = _structured(extension, sample)
        elif extension in _LANGUAGES:
            symbols = list(dict.fromkeys(_SYMBOL.findall(sample)))
            if symbols:
                lines = ["Declares: " + ", ".join(symbols[:25])]
    except Exception as error:  # a parser failure or bug must never break indexing
        # Only the exception type is logged: a parser message can quote a line of the file.
        _LOG.debug("rag.summaries.summarize: could not parse %s (%s); using a generic summary",
                   rel_path, type(error).__name__)
        lines, symbols = [], []
    if not lines:
        lines = _generic(sample)
    header = f"{(language or 'file').capitalize()} {kind} `{rel_path}`."
    summary = _clip(header + " " + " ".join(lines))
    if extension in {".json", ".toml", ".yaml", ".yml", ".ini", ".cfg"}:
        # Configuration values are often credentials: keywords come from keys and the path only.
        source_texts = [" ".join(lines)]
    else:
        source_texts = [sample[:50_000]]
    keywords = _keywords(source_texts, extra=split_identifier(rel_path) + [
        word for symbol in symbols for word in split_identifier(symbol)])
    return summary, keywords
