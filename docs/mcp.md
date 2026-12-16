# Jester MCP

Streamable HTTP endpoint at `/api/mcp` for human-attributed, read-mostly curation
helpers. Production exposure stays off until Homestacks registers the dedicated
MCP Zitadel project and GitOps wiring.

## Auth (Homestacks proof contract)

- Bearer **access tokens only**; opaque introspection (`active`, `iss`, `sub`,
  `aud`, `client_id`).
- Require the configured **issuer**, non-empty **sub**, the app-specific **project
  audience**, and an **allowlisted OAuth client id** — both audience and client
  checks are mandatory (resource indicators are not relied on for targeting).
- Map verified `sub` to `User`, then enforce existing `jester` / `jester-admin`
  roles on every tool call.
- `401` + protected-resource metadata when the token is missing or invalid;
  `403` when the role is insufficient.
- Env (not in `lib/env.ts` yet): `MCP_EXPOSURE_ENABLED`, `MCP_OIDC_ISSUER`,
  `MCP_OIDC_AUDIENCE`, `MCP_OIDC_ALLOWED_CLIENT_IDS`, optional `MCP_RESOURCE_URL`.

Introspection client credentials and route exposure in the cluster are follow-ups
after @thread:thr_t62szittxu lands registration details.

## Tools

| Tool | Scope |
|------|--------|
| `jester_search_memes` | Library search / filters (no triage writes) |
| `jester_posting_calendar_preview` | Read-only schedule preview |
| `jester_create_draft` | Draft posts only; optional `idempotencyKey` |

Publishing, queuing, triage, and Instagram account operations are intentionally
outside this surface.