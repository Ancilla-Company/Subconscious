"""Known providers: where their MCP server and API live, and how to sign in.

A preset is a starting point for ``add_connection``; nothing here is a secret. ``registration``
says how the OAuth client is obtained for the MCP server:

* ``"dcr"``: the authorization server supports Dynamic Client Registration (RFC 7591), so
  signing in needs no setup. Only set where the provider documents it.
* ``None``: not verified. Try the sign-in; if it fails, the provider probably needs a
  pre-registered client id (``oauth_client_id``).

MCP URLs and registration were checked against each provider's documentation when added; they
change, so a failed connect should send the user to ``docs``.
"""

from __future__ import annotations

from dataclasses import dataclass, field


@dataclass(frozen=True, slots=True)
class ProviderPreset:
    key: str
    name: str
    description: str
    mcp_url: str | None = None
    api_base_url: str | None = None
    allowed_hosts: tuple[str, ...] = ()
    registration: str | None = None
    # How the REST API is authenticated when the MCP server is not used.
    api_auth: tuple[str, ...] = ("bearer",)
    docs: str | None = None
    notes: str | None = None
    website: str | None = None
    keywords: tuple[str, ...] = field(default_factory=tuple)

    def to_json(self) -> dict[str, object]:
        return {"key": self.key, "name": self.name, "description": self.description,
                "mcpUrl": self.mcp_url, "apiBaseUrl": self.api_base_url,
                "allowedHosts": list(self.allowed_hosts), "oauthRegistration": self.registration,
                "apiAuth": list(self.api_auth), "docs": self.docs, "notes": self.notes,
                "website": self.website}


PRESETS: tuple[ProviderPreset, ...] = (
    ProviderPreset(
        "atlassian", "Atlassian (Jira, Confluence, Compass)",
        "Jira, Confluence, Jira Service Management and Bitbucket Cloud through Atlassian's remote MCP server.",
        mcp_url="https://mcp.atlassian.com/v2/mcp", api_base_url=None, website="https://www.atlassian.com",
        allowed_hosts=("api.atlassian.com", "*.atlassian.net"), registration="dcr", api_auth=("basic",),
        docs="https://developer.atlassian.com/cloud/rovo-mcp/guides/getting-started/",
        notes="The REST API needs your site, e.g. https://your-site.atlassian.net, and an API token "
              "(basic auth: account email + token).",
        keywords=("jira", "confluence", "bitbucket", "compass", "rovo")),
    ProviderPreset(
        "github", "GitHub", "Repositories, issues and pull requests.",
        mcp_url="https://api.githubcopilot.com/mcp/", api_base_url="https://api.github.com", website="https://github.com",
        allowed_hosts=("api.github.com", "api.githubcopilot.com"), api_auth=("bearer",),
        docs="https://github.com/github/github-mcp-server",
        notes="A personal access token (bearer) works for both the MCP server and the REST API.",
        keywords=("git", "repo", "pull request", "issues")),
    ProviderPreset(
        "linear", "Linear", "Issues, projects and cycles.",
        mcp_url="https://mcp.linear.app/mcp", api_base_url="https://api.linear.app", website="https://linear.app",
        allowed_hosts=("mcp.linear.app", "api.linear.app"), api_auth=("bearer",),
        docs="https://linear.app/docs/mcp", keywords=("issues", "tickets")),
    ProviderPreset(
        "notion", "Notion", "Pages, databases and comments.",
        mcp_url="https://mcp.notion.com/mcp", api_base_url="https://api.notion.com", website="https://www.notion.so",
        allowed_hosts=("mcp.notion.com", "api.notion.com"), api_auth=("bearer",),
        docs="https://developers.notion.com/docs/mcp", keywords=("wiki", "docs", "notes")),
)


def search_presets(query: str, limit: int = 10) -> list[ProviderPreset]:
    """Presets whose key, name, description or keywords contain every word of ``query``."""
    words = [word for word in query.casefold().split() if word]
    if not words:
        return list(PRESETS[:limit])
    found: list[ProviderPreset] = []
    for preset in PRESETS:
        haystack = " ".join((preset.key, preset.name, preset.description, *preset.keywords)).casefold()
        if all(word in haystack for word in words):
            found.append(preset)
    return found[:limit]


def preset_for(key: str | None) -> ProviderPreset | None:
    wanted = (key or "").strip().casefold()
    return next((preset for preset in PRESETS if preset.key == wanted), None)
